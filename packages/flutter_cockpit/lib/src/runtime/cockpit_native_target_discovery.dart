// ignore_for_file: deprecated_member_use

import 'dart:math' as math;

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../control/cockpit_command_type.dart';
import '../extensions/cockpit_app_extension.dart';
import 'cockpit_discovery_policy.dart';
import 'cockpit_locator_scope.dart';
import 'cockpit_runtime_tree_visibility.dart';
import 'cockpit_semantics_bridge.dart';
import 'cockpit_snapshot.dart';
import 'cockpit_target.dart';
import 'cockpit_target_geometry.dart';
import 'cockpit_target_geometry_resolver.dart';
import 'cockpit_target_meta.dart';
import 'cockpit_text_input_request.dart';

// Discovery normalizes text, type names, and locator paths for every visited
// element; module-level patterns avoid recompiling these per call.
final RegExp _whitespacePattern = RegExp(r'\s+');
final RegExp _nonAlphanumericPattern = RegExp(r'[^a-z0-9]+');
final RegExp _trailingSlugDashes = RegExp(r'-+$');
final RegExp _pathCanonicalSeparators = RegExp(r'[>\[\]():\s]+');
final RegExp _counterOrDigitsPattern = RegExp(r'^\d+(?:\s*/\s*\d+)?$');

const Set<String> _containerMetaRoles = <String>{
  'dialog',
  'sheet',
  'menu',
  'list',
};
const Set<String> _controlMetaRoles = <String>{
  'button',
  'input',
  'switch',
  'checkbox',
  'radio',
  'slider',
  'tab',
};
const Set<String> _frameworkWrapperTypeNames = <String>{
  'Container',
  'Card',
  'Material',
  'Ink',
  'Scaffold',
  'AppBar',
  'SafeArea',
  'Form',
  'Tooltip',
  'Scrollbar',
  'Dialog',
  'AlertDialog',
  'SimpleDialog',
  'BottomSheet',
  'ModalBottomSheet',
  'ListView',
  'GridView',
  'CustomScrollView',
  'SingleChildScrollView',
  'PageView',
  'TabBar',
  'TabBarView',
  'NavigationBar',
  'ExpansionTile',
  'CockpitTargetMeta',
  'AnimatedContainer',
  'AnimatedOpacity',
  'AnimatedSwitcher',
  'WillPopScope',
  'PopScope',
  'Hero',
  'Builder',
  'LayoutBuilder',
  'OrientationBuilder',
  'ValueListenableBuilder',
  'StreamBuilder',
  'FutureBuilder',
  'StatefulBuilder',
  'Theme',
  'DefaultTextStyle',
  'MediaQuery',
  'IconTheme',
  'Drawer',
  'EndDrawer',
  'SnackBar',
  'Banner',
  'Stepper',
  'DataTable',
  'PaginatedDataTable',
  'Tab',
  'Chip',
  'ActionChip',
  'ChoiceChip',
  'FilterChip',
  'InputChip',
  'ListTile',
  'ButtonStyleButton',
  'ElevatedButton',
  'FilledButton',
  'OutlinedButton',
  'TextButton',
  'IconButton',
  'FloatingActionButton',
  'TextField',
  'TextFormField',
  'CupertinoButton',
  'CupertinoListTile',
  'CupertinoTextField',
  'CupertinoSearchTextField',
  'CupertinoPageScaffold',
  'CupertinoNavigationBar',
  'CupertinoAlertDialog',
  'CupertinoActionSheet',
  'Checkbox',
  'CheckboxListTile',
  'Switch',
  'SwitchListTile',
  'Radio',
  'RadioListTile',
  'Slider',
  'RangeSlider',
  'PopupMenuButton',
  'DropdownButton',
  'DropdownButtonFormField',
  'Draggable',
  'LongPressDraggable',
  'Dismissible',
  'InteractiveViewer',
  'RefreshIndicator',
  'Scrollable',
};
final RegExp _pathSlashRuns = RegExp(r'/+');
final RegExp _digitsOnlyPattern = RegExp(r'^\d+$');

final class CockpitNativeTargetDiscovery {
  const CockpitNativeTargetDiscovery({
    this.policy = const CockpitDiscoveryPolicy(),
  });

  final CockpitDiscoveryPolicy policy;

  List<CockpitTarget> discover({
    required BuildContext rootContext,
    required String? routeName,
    List<CockpitTarget> explicitTargets = const <CockpitTarget>[],
    bool allowInactiveRouteFallback = false,
    bool includeClippedTargets = false,
    bool includeCoveredRoutes = false,
    List<CockpitWidgetAdapter> widgetAdapters = const <CockpitWidgetAdapter>[],
    CockpitWidgetAdapterContext? widgetAdapterContext,
  }) {
    final rootElement = rootContext as Element;
    final explicitTargetsByElement = _explicitTargetsByElement(explicitTargets);
    final discoveredTargets = <CockpitTarget>[];
    final session = _DiscoverySession();
    // Route scope, offstage state, and viewport clipping are inherited values.
    // Seed them once from the root's real ancestor chain, then maintain them
    // along the DFS instead of re-walking every element's ancestors — this
    // keeps discovery O(tree) instead of O(tree × depth) on deep trees.
    final rootScope = _seedInheritedScope(
      rootElement,
      rootViewport: _globalBoundsFor(rootElement, session),
      explicitTargetsByElement: explicitTargetsByElement,
      session: session,
    );

    void visit(
      Element element,
      Element? parent,
      String path,
      Element? actionableOwner,
      _InheritedDiscoveryScope scope,
    ) {
      final explicitTarget = explicitTargetsByElement[element];
      // Routes covered by an overlay stay invisible to action resolution but
      // remain discoverable for surface snapshots: the page behind a dialog is
      // exactly the context callers need while deciding whether to dismiss it.
      final coveredByOverlay =
          scope.routeScope?.isCurrent == false || scope.coveredByOpaqueOverlay;
      if (!element.mounted ||
          policy.ignoresSubtree(element) ||
          scope.ancestorHidden ||
          (coveredByOverlay &&
              !includeCoveredRoutes &&
              !allowInactiveRouteFallback) ||
          _isControlTarget(explicitTarget)) {
        return;
      }

      // Ancestor-derived results flow down the DFS from the parent's memos,
      // keeping the per-element handler family O(1).
      _deriveAncestorScanResults(element, parent, session);

      final effectiveViewport = _marksViewportBoundary(element)
          ? _intersectViewports(scope.effectiveViewport, element, session)
          : scope.effectiveViewport;

      final isRenderable = _isRenderable(element);
      final targetRouteName = _effectiveDiscoveryRouteName(
        scope.routeScope,
        fallbackRouteName: routeName,
        preserveUnnamedRoute: includeCoveredRoutes,
      );
      final inViewport =
          includeClippedTargets ||
          _overlapsClippedViewport(element, effectiveViewport, session);
      final absorbedByMeta = session.absorbedMetaElements.contains(element);
      final baseCandidate =
          !absorbedByMeta &&
              explicitTarget == null &&
              isRenderable &&
              inViewport
          ? _buildTarget(
              element,
              routeName: targetRouteName,
              path: path,
              parent: parent,
              actionableOwner: actionableOwner,
              pointerBlocked: scope.pointerBlocked,
              coveredByOverlay: coveredByOverlay,
              session: session,
            )
          : null;
      final inspection =
          !absorbedByMeta &&
              explicitTarget == null &&
              isRenderable &&
              inViewport &&
              widgetAdapters.isNotEmpty &&
              widgetAdapterContext != null
          ? _inspectWithWidgetAdapters(
              element,
              widgetAdapters,
              widgetAdapterContext,
            )
          : null;
      final candidate = inspection == null
          ? baseCandidate
          : _applyWidgetInspection(
              element,
              base: baseCandidate,
              inspection: inspection,
              routeName: targetRouteName,
              path: path,
              parent: parent,
              coveredByOverlay: coveredByOverlay,
              session: session,
            );
      final hasMeaningfulViewportExposure =
          candidate == null ||
          _hasMeaningfulClippedViewportExposure(
            element,
            effectiveViewport,
            strictVisibility:
                candidate.supportedCommands.isEmpty &&
                candidate.control == null,
            session: session,
          );
      final createsActionableScope =
          absorbedByMeta ||
          (candidate != null &&
              hasMeaningfulViewportExposure &&
              _ownsDescendantScope(
                element.widget,
                candidate.supportedCommands,
                candidate.control,
              ));
      if (candidate != null &&
          (includeClippedTargets || hasMeaningfulViewportExposure)) {
        discoveredTargets.add(
          hasMeaningfulViewportExposure
              ? candidate
              : _copyWithVisibility(candidate, isVisible: false),
        );
      }
      if (inspection != null &&
          inspection.virtualTargets.isNotEmpty &&
          (includeClippedTargets || hasMeaningfulViewportExposure)) {
        final ancestors = _extractLocatorAncestors(
          element,
          routeName: targetRouteName,
          session: session,
          parent: parent,
        );
        for (final virtualTarget in inspection.virtualTargets) {
          final target = _buildVirtualTarget(
            element,
            virtualTarget: virtualTarget,
            routeName: targetRouteName,
            path: path,
            coveredByOverlay: coveredByOverlay,
            effectiveViewport: effectiveViewport,
            ancestors: ancestors,
          );
          if (includeClippedTargets || target.isVisible) {
            discoveredTargets.add(target);
          }
        }
      }
      if (policy.stopsTraversal(element)) {
        return;
      }

      final childScope = scope.scopeForChildren(
        element,
        effectiveViewport: effectiveViewport,
      );
      var childIndex = 0;
      element.visitChildElements((child) {
        final effectiveChildScope =
            cockpitIsChildHiddenByOpaqueOverlay(element, child)
            ? childScope.withCoveredByOpaqueOverlay()
            : childScope;
        visit(
          child,
          element,
          '$path.$childIndex',
          createsActionableScope ? element : actionableOwner,
          effectiveChildScope,
        );
        childIndex += 1;
      });
    }

    visit(rootElement, null, 'root', null, rootScope);
    return _deduplicateDiscoveredTargets(discoveredTargets);
  }

  bool hasTarget({
    required BuildContext rootContext,
    required String? routeName,
    List<CockpitTarget> explicitTargets = const <CockpitTarget>[],
    bool allowInactiveRouteFallback = false,
    List<CockpitWidgetAdapter> widgetAdapters = const <CockpitWidgetAdapter>[],
    CockpitWidgetAdapterContext? widgetAdapterContext,
  }) {
    final rootElement = rootContext as Element;
    final explicitTargetsByElement = _explicitTargetsByElement(explicitTargets);
    var found = false;
    final session = _DiscoverySession();
    final rootScope = _seedInheritedScope(
      rootElement,
      rootViewport: _globalBoundsFor(rootElement, session),
      explicitTargetsByElement: explicitTargetsByElement,
      session: session,
    );

    void visit(
      Element element,
      Element? parent,
      String path,
      Element? actionableOwner,
      _InheritedDiscoveryScope scope,
    ) {
      final explicitTarget = explicitTargetsByElement[element];
      if (found ||
          !element.mounted ||
          policy.ignoresSubtree(element) ||
          scope.ancestorHidden ||
          (!allowInactiveRouteFallback &&
              (scope.routeScope?.isCurrent == false ||
                  scope.coveredByOpaqueOverlay)) ||
          _isControlTarget(explicitTarget)) {
        return;
      }

      // Ancestor-derived results flow down the DFS from the parent's memos,
      // keeping the per-element handler family O(1).
      _deriveAncestorScanResults(element, parent, session);

      final isRenderable = _isRenderable(element);
      final targetRouteName = _effectiveDiscoveryRouteName(
        scope.routeScope,
        fallbackRouteName: routeName,
      );
      final candidateRouteMatches = _matchesDiscoveryRoute(
        targetRouteName,
        routeName: routeName,
        allowInactiveRouteFallback: allowInactiveRouteFallback,
      );
      final effectiveViewport = _marksViewportBoundary(element)
          ? _intersectViewports(scope.effectiveViewport, element, session)
          : scope.effectiveViewport;
      final inViewport = _overlapsClippedViewport(
        element,
        effectiveViewport,
        session,
      );
      final baseCandidate =
          explicitTarget == null &&
              candidateRouteMatches &&
              isRenderable &&
              inViewport
          ? _buildTarget(
              element,
              routeName: targetRouteName,
              path: path,
              parent: parent,
              actionableOwner: actionableOwner,
              pointerBlocked: scope.pointerBlocked,
              session: session,
            )
          : null;
      final inspection =
          explicitTarget == null &&
              candidateRouteMatches &&
              isRenderable &&
              inViewport &&
              widgetAdapters.isNotEmpty &&
              widgetAdapterContext != null
          ? _inspectWithWidgetAdapters(
              element,
              widgetAdapters,
              widgetAdapterContext,
            )
          : null;
      final candidate = inspection == null
          ? baseCandidate
          : _applyWidgetInspection(
              element,
              base: baseCandidate,
              inspection: inspection,
              routeName: targetRouteName,
              path: path,
              parent: parent,
              coveredByOverlay: false,
              session: session,
            );
      final hasMeaningfulViewportExposure =
          candidate == null ||
          _hasMeaningfulClippedViewportExposure(
            element,
            effectiveViewport,
            strictVisibility:
                candidate.supportedCommands.isEmpty &&
                candidate.control == null,
            session: session,
          );
      final createsActionableScope =
          candidate != null &&
          hasMeaningfulViewportExposure &&
          _ownsDescendantScope(
            element.widget,
            candidate.supportedCommands,
            candidate.control,
          );
      if (candidate != null && hasMeaningfulViewportExposure) {
        found = true;
        return;
      }
      if (policy.stopsTraversal(element)) {
        return;
      }

      final childScope = scope.scopeForChildren(
        element,
        effectiveViewport: effectiveViewport,
      );
      var childIndex = 0;
      element.visitChildElements((child) {
        final effectiveChildScope =
            cockpitIsChildHiddenByOpaqueOverlay(element, child)
            ? childScope.withCoveredByOpaqueOverlay()
            : childScope;
        visit(
          child,
          element,
          '$path.$childIndex',
          createsActionableScope ? element : actionableOwner,
          effectiveChildScope,
        );
        childIndex += 1;
      });
    }

    visit(rootElement, null, 'root', null, rootScope);
    return found;
  }

  /// Discovers native action targets related to one already matched element.
  ///
  /// Ancestors are resolved along the single root-to-element chain. A
  /// descendant scan is used only when that chain owns no actionable target,
  /// avoiding a full-surface discovery for ordinary controls.
  List<CockpitTarget> discoverRelatedActionTargets({
    required BuildContext rootContext,
    required Element element,
    required String? routeName,
    required CockpitCommandType requiredCommand,
    List<CockpitTarget> explicitTargets = const <CockpitTarget>[],
    bool includeInferredInteraction = false,
  }) {
    final rootElement = rootContext as Element;
    if (!rootElement.mounted || !element.mounted) {
      return const <CockpitTarget>[];
    }

    final chain = <Element>[element];
    var reachedRoot = identical(rootElement, element);
    if (!reachedRoot) {
      element.visitAncestorElements((ancestor) {
        chain.add(ancestor);
        if (identical(ancestor, rootElement)) {
          reachedRoot = true;
          return false;
        }
        return true;
      });
    }
    if (!reachedRoot) {
      return const <CockpitTarget>[];
    }

    final explicitTargetsByElement = _explicitTargetsByElement(explicitTargets);
    final session = _DiscoverySession();
    var scope = _seedInheritedScope(
      rootElement,
      rootViewport: _globalBoundsFor(rootElement, session),
      explicitTargetsByElement: explicitTargetsByElement,
      session: session,
    );
    Element? actionableOwner;
    Element? chainParent;
    final ancestorActions = <CockpitTarget>[];

    for (final candidateElement in chain.reversed) {
      final explicitTarget = explicitTargetsByElement[candidateElement];
      if (!candidateElement.mounted ||
          policy.ignoresSubtree(candidateElement) ||
          scope.ancestorHidden ||
          scope.routeScope?.isCurrent == false) {
        return const <CockpitTarget>[];
      }

      // The chain iteration knows each candidate's parent, so the
      // ancestor-derived results flow down exactly like the DFS.
      _deriveAncestorScanResults(candidateElement, chainParent, session);

      final effectiveViewport = _marksViewportBoundary(candidateElement)
          ? _intersectViewports(
              scope.effectiveViewport,
              candidateElement,
              session,
            )
          : scope.effectiveViewport;
      final targetRouteName = _effectiveDiscoveryRouteName(
        scope.routeScope,
        fallbackRouteName: routeName,
      );
      final target =
          explicitTarget == null &&
              _isRenderable(candidateElement) &&
              _overlapsClippedViewport(
                candidateElement,
                effectiveViewport,
                session,
              )
          ? _buildTarget(
              candidateElement,
              routeName: targetRouteName,
              path: _locatorPathForElement(candidateElement, session),
              parent: chainParent,
              actionableOwner: actionableOwner,
              pointerBlocked: scope.pointerBlocked,
              session: session,
              includeInferredInteraction: includeInferredInteraction,
            )
          : null;
      final exposed =
          target != null &&
          _hasMeaningfulClippedViewportExposure(
            candidateElement,
            effectiveViewport,
            strictVisibility: false,
            session: session,
          );
      final ownsRequestedCommand =
          target != null &&
          exposed &&
          _ownsRelatedCommand(
            candidateElement,
            target,
            requiredCommand,
            session,
          );
      if (ownsRequestedCommand) {
        ancestorActions.add(target);
      }

      // Only an ancestor that owns the requested command may claim the
      // discovery scope. Gesture wrappers such as a swipe-to-delete
      // GestureDetector and the surrounding Scrollable expose other pointer
      // commands, but must not hide a descendant InkWell's long-press/tap or
      // a slider's semantic adjustment when resolving that specific action.
      if (_isControlTarget(explicitTarget) ||
          (target != null &&
              exposed &&
              (ownsRequestedCommand ||
                  _controlOwnsSubtree(
                    candidateElement.widget,
                    target.control,
                  )))) {
        actionableOwner = candidateElement;
      }
      scope = scope.scopeForChildren(
        candidateElement,
        effectiveViewport: effectiveViewport,
      );
      chainParent = candidateElement;
    }

    if (ancestorActions.isNotEmpty || actionableOwner != null) {
      return _deduplicateDiscoveredTargets(ancestorActions);
    }

    final descendantTargets =
        discover(
              rootContext: element,
              routeName: routeName,
              explicitTargets: explicitTargets,
            )
            .where(
              (target) => target.supportedCommands.contains(requiredCommand),
            )
            .toList(growable: false);
    return descendantTargets;
  }

  bool _ownsRelatedCommand(
    Element element,
    CockpitTarget target,
    CockpitCommandType requiredCommand,
    _DiscoverySession session,
  ) {
    if (!target.supportedCommands.contains(requiredCommand)) {
      return false;
    }
    if (requiredCommand != CockpitCommandType.tap ||
        element.widget is! Listener) {
      return true;
    }
    final listener = element.widget as Listener;
    final hasCompleteContact =
        listener.onPointerDown != null && listener.onPointerUp != null;
    return hasCompleteContact ||
        _cupertinoSegmentControlAncestor(element, session) != null;
  }

  bool _matchesDiscoveryRoute(
    String? targetRouteName, {
    required String? routeName,
    required bool allowInactiveRouteFallback,
  }) {
    if (allowInactiveRouteFallback) {
      return true;
    }
    if (routeName == null || routeName.isEmpty) {
      return true;
    }
    return targetRouteName == routeName;
  }

  List<CockpitTarget> _deduplicateDiscoveredTargets(
    List<CockpitTarget> targets,
  ) {
    final deduplicated = <CockpitTarget>[];
    final bucketsByRoute = <String, Map<String, List<int>>>{};
    final ancestry = _ElementAncestryCache();
    final geometries = Map<CockpitTarget, CockpitTargetGeometry?>.identity();

    void indexTarget(int index, CockpitTarget target) {
      final routeBuckets = bucketsByRoute.putIfAbsent(
        target.routeName,
        () => <String, List<int>>{},
      );
      for (final signal in _deduplicationSignals(target)) {
        final indices = routeBuckets.putIfAbsent(signal, () => <int>[]);
        if (indices.isEmpty || indices.last != index) {
          indices.add(index);
        }
      }
    }

    int findDuplicateIndex(CockpitTarget target) {
      final routeBuckets = bucketsByRoute[target.routeName];
      if (routeBuckets == null) {
        return -1;
      }
      final candidateIndices = <int>{};
      for (final signal in _deduplicationSignals(target)) {
        final indices = routeBuckets[signal];
        if (indices != null) {
          candidateIndices.addAll(indices);
        }
      }
      if (candidateIndices.isEmpty) {
        return -1;
      }
      final orderedIndices = candidateIndices.length == 1
          ? candidateIndices
          : (candidateIndices.toList()..sort());
      for (final index in orderedIndices) {
        final existing = deduplicated[index];
        if (_isDuplicatePassiveTarget(
              existing,
              target,
              ancestry: ancestry,
              geometries: geometries,
            ) ||
            _isDuplicateCupertinoSegmentTarget(
              existing,
              target,
              ancestry: ancestry,
              geometries: geometries,
            ) ||
            _isDuplicateWrappedControl(
              existing,
              target,
              ancestry: ancestry,
              geometries: geometries,
            )) {
          return index;
        }
      }
      return -1;
    }

    for (final target in targets) {
      final duplicateIndex = findDuplicateIndex(target);
      if (duplicateIndex == -1) {
        final index = deduplicated.length;
        deduplicated.add(target);
        indexTarget(index, target);
        continue;
      }
      final preferred = _preferredDuplicateTarget(
        deduplicated[duplicateIndex],
        target,
      );
      deduplicated[duplicateIndex] = preferred;
      indexTarget(duplicateIndex, preferred);
    }
    return deduplicated;
  }

  Iterable<String> _deduplicationSignals(CockpitTarget target) sync* {
    final text = target.text;
    if (text != null && text.isNotEmpty) yield text;
    final tooltip = target.tooltip;
    if (tooltip != null && tooltip.isNotEmpty && tooltip != text) {
      yield tooltip;
    }
    final semanticId = target.semanticId;
    if (semanticId != null &&
        semanticId.isNotEmpty &&
        semanticId != text &&
        semanticId != tooltip) {
      yield semanticId;
    }
    final cockpitId = target.cockpitId;
    if (cockpitId != null &&
        cockpitId.isNotEmpty &&
        cockpitId != text &&
        cockpitId != tooltip &&
        cockpitId != semanticId) {
      yield cockpitId;
    }
  }

  CockpitTargetGeometry? _cachedGeometry(
    CockpitTarget target,
    Map<CockpitTarget, CockpitTargetGeometry?>? cache,
  ) {
    if (cache == null) {
      return CockpitTargetGeometryResolver.maybeFromTarget(target);
    }
    if (cache.containsKey(target)) {
      return cache[target];
    }
    final geometry = CockpitTargetGeometryResolver.maybeFromTarget(target);
    cache[target] = geometry;
    return geometry;
  }

  bool _isDuplicateCupertinoSegmentTarget(
    CockpitTarget left,
    CockpitTarget right, {
    _ElementAncestryCache? ancestry,
    Map<CockpitTarget, CockpitTargetGeometry?>? geometries,
  }) {
    if (left.typeName != 'CupertinoSegment' ||
        right.typeName != 'CupertinoSegment' ||
        left.routeName != right.routeName ||
        !_sameNonEmptySignal(left.text, right.text)) {
      return false;
    }
    final leftControl = _cupertinoSegmentAncestor(left);
    final rightControl = _cupertinoSegmentAncestor(right);
    if (leftControl == null || rightControl == null) {
      return false;
    }
    if (leftControl.keyValue != rightControl.keyValue ||
        leftControl.path != rightControl.path) {
      return false;
    }
    final leftElement = left.diagnosticNodeProvider?.call();
    final rightElement = right.diagnosticNodeProvider?.call();
    if (leftElement is Element &&
        rightElement is Element &&
        (ancestry?.areRelated(leftElement, rightElement) ??
            _areRelatedElements(leftElement, rightElement))) {
      return true;
    }
    final leftGeometry = _cachedGeometry(left, geometries);
    final rightGeometry = _cachedGeometry(right, geometries);
    if (leftGeometry == null || rightGeometry == null) {
      return false;
    }
    final leftRect = Rect.fromLTWH(
      leftGeometry.left,
      leftGeometry.top,
      leftGeometry.width,
      leftGeometry.height,
    );
    final rightRect = Rect.fromLTWH(
      rightGeometry.left,
      rightGeometry.top,
      rightGeometry.width,
      rightGeometry.height,
    );
    final intersection = leftRect.intersect(rightRect);
    if (intersection.isEmpty) {
      return false;
    }
    final leftArea = (leftRect.width * leftRect.height).clamp(
      1.0,
      double.infinity,
    );
    final rightArea = (rightRect.width * rightRect.height).clamp(
      1.0,
      double.infinity,
    );
    final smallerArea = leftArea < rightArea ? leftArea : rightArea;
    return intersection.width * intersection.height >= smallerArea * 0.9;
  }

  bool _isDuplicateWrappedControl(
    CockpitTarget left,
    CockpitTarget right, {
    _ElementAncestryCache? ancestry,
    Map<CockpitTarget, CockpitTargetGeometry?>? geometries,
  }) {
    if (!_isControlTarget(left) || !_isControlTarget(right)) {
      return false;
    }
    if (left.routeName != right.routeName ||
        !_hasDuplicateControlSignal(left, right)) {
      return false;
    }
    // Distinct keys prove distinct addressable controls — a card and the
    // nested chip it carries may share text and commands, but both stay
    // individually targetable. A pure Semantics wrapper is not its own
    // control and still collapses into the standard control it describes.
    final leftKey = left.keyValue;
    final rightKey = right.keyValue;
    if (leftKey != null &&
        leftKey.isNotEmpty &&
        rightKey != null &&
        rightKey.isNotEmpty &&
        leftKey != rightKey &&
        left.typeName != 'Semantics' &&
        right.typeName != 'Semantics') {
      return false;
    }
    final leftCockpitId = left.cockpitId;
    final rightCockpitId = right.cockpitId;
    if (leftCockpitId != null &&
        leftCockpitId.isNotEmpty &&
        rightCockpitId != null &&
        rightCockpitId.isNotEmpty &&
        leftCockpitId != rightCockpitId &&
        left.typeName != 'Semantics' &&
        right.typeName != 'Semantics') {
      return false;
    }
    final leftCommands = left.supportedCommands;
    final rightCommands = right.supportedCommands;
    if (!leftCommands.containsAll(rightCommands) &&
        !rightCommands.containsAll(leftCommands)) {
      return false;
    }

    final leftElement = left.diagnosticNodeProvider?.call();
    final rightElement = right.diagnosticNodeProvider?.call();
    if (leftElement is! Element ||
        rightElement is! Element ||
        !(ancestry?.areRelated(leftElement, rightElement) ??
            _areRelatedElements(leftElement, rightElement))) {
      return false;
    }

    final leftGeometry = _cachedGeometry(left, geometries);
    final rightGeometry = _cachedGeometry(right, geometries);
    if (leftGeometry == null || rightGeometry == null) {
      return false;
    }
    final leftRect = Rect.fromLTWH(
      leftGeometry.left,
      leftGeometry.top,
      leftGeometry.width,
      leftGeometry.height,
    );
    final rightRect = Rect.fromLTWH(
      rightGeometry.left,
      rightGeometry.top,
      rightGeometry.width,
      rightGeometry.height,
    );
    final intersection = leftRect.intersect(rightRect);
    if (intersection.isEmpty) {
      return false;
    }
    final leftArea = (leftRect.width * leftRect.height).clamp(
      1.0,
      double.infinity,
    );
    final rightArea = (rightRect.width * rightRect.height).clamp(
      1.0,
      double.infinity,
    );
    final smallerArea = leftArea < rightArea ? leftArea : rightArea;
    return intersection.width * intersection.height >= smallerArea * 0.9;
  }

  bool _hasDuplicateControlSignal(CockpitTarget left, CockpitTarget right) =>
      _sameNonEmptySignal(left.tooltip, right.tooltip) ||
      _sameNonEmptySignal(left.text, right.text) ||
      _sameNonEmptySignal(left.semanticId, right.semanticId) ||
      _sameNonEmptySignal(left.cockpitId, right.cockpitId);

  CockpitSnapshotAncestor? _cupertinoSegmentAncestor(CockpitTarget target) {
    for (final ancestor in target.locatorAncestors.reversed) {
      if (ancestor.typeName.startsWith('CupertinoSegmentedControl') ||
          ancestor.typeName.startsWith('CupertinoSlidingSegmentedControl')) {
        return ancestor;
      }
    }
    return null;
  }

  bool _isDuplicatePassiveTarget(
    CockpitTarget left,
    CockpitTarget right, {
    _ElementAncestryCache? ancestry,
    Map<CockpitTarget, CockpitTargetGeometry?>? geometries,
  }) {
    if (_isControlTarget(left) || _isControlTarget(right)) {
      return false;
    }
    if (left.routeName != right.routeName) {
      return false;
    }
    if (!_hasDuplicatePassiveSignal(left, right)) {
      return false;
    }

    final leftElement = left.diagnosticNodeProvider?.call();
    final rightElement = right.diagnosticNodeProvider?.call();
    if (leftElement is Element && rightElement is Element) {
      if (!(ancestry?.areRelated(leftElement, rightElement) ??
          _areRelatedElements(leftElement, rightElement))) {
        return false;
      }
    }

    final leftGeometry = _cachedGeometry(left, geometries);
    final rightGeometry = _cachedGeometry(right, geometries);
    if (leftGeometry == null || rightGeometry == null) {
      return true;
    }

    final leftRect = Rect.fromLTWH(
      leftGeometry.left,
      leftGeometry.top,
      leftGeometry.width,
      leftGeometry.height,
    );
    final rightRect = Rect.fromLTWH(
      rightGeometry.left,
      rightGeometry.top,
      rightGeometry.width,
      rightGeometry.height,
    );
    final intersection = leftRect.intersect(rightRect);
    if (intersection.isEmpty) {
      return false;
    }
    final overlapArea = intersection.width * intersection.height;
    final minArea = (leftRect.width * leftRect.height).clamp(
      1.0,
      double.infinity,
    );
    final rightArea = (rightRect.width * rightRect.height).clamp(
      1.0,
      double.infinity,
    );
    final requiredArea = minArea < rightArea ? minArea : rightArea;
    return overlapArea >= requiredArea * 0.9;
  }

  bool _hasDuplicatePassiveSignal(CockpitTarget left, CockpitTarget right) {
    if (_sameNonEmptySignal(left.text, right.text)) {
      return true;
    }

    if (!_sameNonEmptySignal(left.semanticId, right.semanticId)) {
      return false;
    }

    final label = left.semanticId;
    if (label == null || label.isEmpty) {
      return false;
    }

    return _isPassiveSemanticOnlyTarget(left, label) &&
        _isPassiveSemanticOnlyTarget(right, label);
  }

  bool _isPassiveSemanticOnlyTarget(CockpitTarget target, String label) {
    if (_isControlTarget(target)) {
      return false;
    }
    if (target.text != null && target.text!.isNotEmpty) {
      if (target.text != label || _isTextContentTarget(target)) {
        return false;
      }
    }
    if (target.tooltip != null && target.tooltip!.isNotEmpty) {
      return false;
    }
    if (target.cockpitId != null &&
        target.cockpitId!.isNotEmpty &&
        target.cockpitId != label) {
      return false;
    }
    return target.semanticId == label;
  }

  bool _isTextContentTarget(CockpitTarget target) {
    return switch (target.typeName) {
      'Text' || 'RichText' || 'EditableText' => true,
      _ => false,
    };
  }

  bool _sameNonEmptySignal(String? left, String? right) {
    return left != null &&
        right != null &&
        left.isNotEmpty &&
        right.isNotEmpty &&
        left == right;
  }

  bool _areRelatedElements(Element left, Element right) {
    if (identical(left, right)) {
      return true;
    }

    var related = false;
    left.visitAncestorElements((ancestor) {
      if (identical(ancestor, right)) {
        related = true;
        return false;
      }
      return true;
    });
    if (related) {
      return true;
    }

    right.visitAncestorElements((ancestor) {
      if (identical(ancestor, left)) {
        related = true;
        return false;
      }
      return true;
    });
    return related;
  }

  CockpitTarget _preferredDuplicateTarget(
    CockpitTarget existing,
    CockpitTarget candidate,
  ) {
    // A public control — one carrying control state or a stable key — outranks
    // both action-bearing plumbing and peer wrappers: a disabled
    // FilledButton must keep its identity instead of collapsing into the
    // button's internal MouseRegion hover surface.
    final existingIsPublic =
        existing.control != null || _hasStableKey(existing);
    final candidateIsPublic =
        candidate.control != null || _hasStableKey(candidate);
    if (existingIsPublic != candidateIsPublic) {
      return existingIsPublic ? existing : candidate;
    }
    final existingIsActionable = existing.supportedCommands.isNotEmpty;
    final candidateIsActionable = candidate.supportedCommands.isNotEmpty;
    if (existingIsActionable != candidateIsActionable) {
      return existingIsActionable ? existing : candidate;
    }
    final existingHasKey = _hasStableKey(existing);
    final candidateHasKey = _hasStableKey(candidate);
    if (existingHasKey != candidateHasKey) {
      return existingHasKey ? existing : candidate;
    }

    final existingElement = existing.diagnosticNodeProvider?.call();
    final candidateElement = candidate.diagnosticNodeProvider?.call();
    final existingType = existing.typeName;
    final candidateType = candidate.typeName;
    final existingIsSemantics = existingType == 'Semantics';
    final candidateIsSemantics = candidateType == 'Semantics';
    if (existingIsSemantics != candidateIsSemantics) {
      return candidateIsSemantics ? existing : candidate;
    }

    if (existingElement is Element && candidateElement is Element) {
      if (_isAncestorOf(existingElement, candidateElement)) {
        return candidate;
      }
      if (_isAncestorOf(candidateElement, existingElement)) {
        return existing;
      }
    }

    final existingGeometry = CockpitTargetGeometryResolver.maybeFromTarget(
      existing,
    );
    final candidateGeometry = CockpitTargetGeometryResolver.maybeFromTarget(
      candidate,
    );
    if (existingGeometry != null && candidateGeometry != null) {
      final existingArea = existingGeometry.width * existingGeometry.height;
      final candidateArea = candidateGeometry.width * candidateGeometry.height;
      if (candidateArea < existingArea) {
        return candidate;
      }
      if (existingArea < candidateArea) {
        return existing;
      }
    }

    return existing.registrationId.compareTo(candidate.registrationId) <= 0
        ? existing
        : candidate;
  }

  bool _hasStableKey(CockpitTarget target) =>
      target.keyValue != null && target.keyValue!.isNotEmpty;

  bool _isAncestorOf(Element ancestor, Element descendant) {
    var isAncestor = false;
    descendant.visitAncestorElements((candidate) {
      if (identical(candidate, ancestor)) {
        isAncestor = true;
        return false;
      }
      return true;
    });
    return isAncestor;
  }

  /// Global paint bounds of [element]'s render box, memoized per element for
  /// one session (null = no RenderBox / no size yet).
  ///
  /// Every geometry consumer in a pass (viewport-overlap gate, meaningful
  /// exposure ratios, viewport intersections) asks for the same bounds, and a
  /// raw `localToGlobal` walks the whole render tree to the root per call. On
  /// deep trees that made one discovery pass cost O(elements x render depth);
  /// threading the transform per render edge instead collapses it to O(tree).
  Rect? _globalBoundsFor(Element element, _DiscoverySession session) {
    final boundsByElement = session.globalBounds;
    if (boundsByElement.containsKey(element)) {
      return boundsByElement[element];
    }
    final renderObject = element.findRenderObject();
    final bounds = renderObject is RenderBox && renderObject.hasSize
        ? MatrixUtils.transformPoint(
                _globalTransformFor(renderObject, session),
                Offset.zero,
              ) &
              renderObject.size
        : null;
    boundsByElement[element] = bounds;
    return bounds;
  }

  /// Transform from [renderObject]'s paint space to the root render node's
  /// space — the matrix behind `RenderBox.localToGlobal(_, ancestor: null)` —
  /// computed by threading the accumulated matrix down the render chain so
  /// each render edge's paint transform is applied once per session instead
  /// of once per queried descendant.
  ///
  /// Replicates `RenderObject.getTransformTo(null)` exactly: every ancestor's
  /// [RenderObject.applyPaintTransform] hook (parentData offsets, transform
  /// matrices, fitted boxes, zeroed-out edges) is applied top-down into the
  /// accumulated matrix in the same order `getTransformTo` applies them, and
  /// the pipeline root node's own transform is excluded because
  /// `localToGlobal` reports the root's logical-pixel coordinates.
  Matrix4 _globalTransformFor(
    RenderObject renderObject,
    _DiscoverySession session,
  ) {
    final transforms = session.globalTransforms;
    final memoized = transforms[renderObject];
    if (memoized != null) {
      return memoized;
    }

    // Collect the un-memoized chain child-first. The topmost node seeds the
    // replay: either a memoized ancestor or the pipeline root (identity).
    final chain = <RenderObject>[renderObject];
    Matrix4 seed;
    RenderObject current = renderObject;
    while (true) {
      final parent = current.parent;
      if (parent == null) {
        seed = Matrix4.identity();
        transforms[current] = seed;
        break;
      }
      final memo = transforms[parent];
      if (memo != null) {
        seed = memo;
        break;
      }
      chain.add(parent);
      current = parent;
    }

    var transform = seed;
    for (var index = chain.length - 1; index >= 0; index -= 1) {
      final child = chain[index];
      final parent = child.parent;
      final childTransform = transform.clone();
      if (parent != null && parent.parent != null) {
        parent.applyPaintTransform(child, childTransform);
      }
      transforms[child] = childTransform;
      transform = childTransform;
    }
    return transform;
  }

  /// Walks [element]'s ancestors lazily, nearest → root, excluding the
  /// element itself.
  ///
  /// Every consumer breaks at its first memo hit (or finding predicate), so
  /// the chain is deliberately NOT materialized per element: materializing
  /// copies the parent's full chain — O(depth) per element — while a lazy
  /// walk only pays for the steps each resolver actually takes. Repeated
  /// whole-chain questions (segment ancestors, nearest scrollable, labels,
  /// hover, …) are memoized in the session instead, derived parent-first by
  /// the discovery DFS.
  Iterable<Element> _ancestorChainFor(Element element) sync* {
    for (
      Element? current = _parentElementOf(element);
      current != null;
      current = _parentElementOf(current)
    ) {
      yield current;
    }
  }

  Element? _parentElementOf(Element element) {
    Element? parent;
    element.visitAncestorElements((ancestor) {
      parent = ancestor;
      return false;
    });
    return parent;
  }

  /// Memoized `element.widget.runtimeType.toString()` for one session, so the
  /// ancestor-scan predicates never allocate the same type name twice.
  String _typeNameFor(Element element, _DiscoverySession session) =>
      session.typeNames[element] ??= element.widget.runtimeType.toString();

  /// Derives [element]'s per-element ancestor-scan results from its parent's
  /// memoized results, so the handler family costs O(1) per element instead
  /// of one chain scan per family member.
  ///
  /// Each result is pure w.r.t. (element, session) — the underlying widget
  /// state is frozen for the synchronous discovery pass — so the DFS carries
  /// them down like the inherited scope. Query paths without a known parent
  /// fall back to the chain scan inside each resolver.
  void _deriveAncestorScanResults(
    Element element,
    Element? parent,
    _DiscoverySession session,
  ) {
    final cupertinoSegments = session.cupertinoSegmentAncestors;
    if (!cupertinoSegments.containsKey(element)) {
      cupertinoSegments[element] = parent == null
          ? _cupertinoSegmentControlAncestor(element, session)
          : _isCupertinoSegmentControlWidget(parent.widget)
          ? parent
          : _cupertinoSegmentControlAncestor(parent, session);
    }
    final materialSegments = session.materialSegmentAncestors;
    if (!materialSegments.containsKey(element)) {
      materialSegments[element] = parent == null
          ? _materialSegmentControlAncestor(element, session)
          : parent.widget is SegmentedButton
          ? parent
          : _materialSegmentControlAncestor(parent, session);
    }
    final scrollables = session.nearestScrollables;
    if (!scrollables.containsKey(element)) {
      scrollables[element] = _marksViewportBoundary(element)
          ? element
          : parent == null
          ? _nearestScrollableElement(element, session)
          : _nearestScrollableElement(parent, session);
    }
    final inputLabels = session.inheritedInputLabels;
    if (!inputLabels.containsKey(element)) {
      inputLabels[element] = parent == null
          ? _inheritedInputLabelForElement(element, session)
          : _inputLabelFromWidget(parent.widget) ??
                _inheritedInputLabelForElement(parent, session);
    }
    final inputErrors = session.inheritedInputErrors;
    if (!inputErrors.containsKey(element)) {
      inputErrors[element] = parent == null
          ? _inheritedInputErrorForElement(element, session)
          : _inputErrorFromWidget(parent.widget) ??
                _inheritedInputErrorForElement(parent, session);
    }
  }

  /// Resolves the inherited offstage and viewport state for the discovery root.
  _InheritedDiscoveryScope _seedInheritedScope(
    Element rootElement, {
    required Rect? rootViewport,
    Map<Element, CockpitTarget> explicitTargetsByElement =
        const <Element, CockpitTarget>{},
    required _DiscoverySession session,
  }) {
    var ancestorHidden = false;
    var pointerBlocked = false;
    var coveredByOpaqueOverlay = false;
    _CockpitRouteScope? routeScope;
    var effectiveViewport = rootViewport;

    if (rootElement.mounted) {
      var prevChild = rootElement;
      rootElement.visitAncestorElements((ancestor) {
        final widget = ancestor.widget;
        if (widget is Offstage && widget.offstage) {
          ancestorHidden = true;
        }
        if (cockpitVisibilityForWidget(widget) == false) {
          ancestorHidden = true;
        }
        if (cockpitIsChildHiddenByOpaqueOverlay(ancestor, prevChild)) {
          coveredByOpaqueOverlay = true;
        }
        // A registered explicit target above the discovery root covers the
        // whole discovered subtree, matching the previous per-element
        // ancestor-coverage check.
        if (_isControlTarget(explicitTargetsByElement[ancestor])) {
          ancestorHidden = true;
        }
        pointerBlocked = pointerBlocked || _blocksPointerForDescendants(widget);
        routeScope ??= _cockpitRouteScopeForWidget(widget);
        if (_marksViewportBoundary(ancestor)) {
          effectiveViewport = _intersectViewports(
            effectiveViewport,
            ancestor,
            session,
          );
        }
        prevChild = ancestor;
        return true;
      });
    }

    return _InheritedDiscoveryScope(
      ancestorHidden: ancestorHidden,
      pointerBlocked: pointerBlocked,
      effectiveViewport: effectiveViewport,
      routeScope: routeScope,
      coveredByOpaqueOverlay: coveredByOpaqueOverlay,
    );
  }

  Rect? _intersectViewports(
    Rect? current,
    Element boundaryElement,
    _DiscoverySession session,
  ) {
    final viewport = _globalBoundsFor(boundaryElement, session);
    if (viewport == null) {
      return current;
    }
    return current == null ? viewport : current.intersect(viewport);
  }

  CockpitTarget? _buildTarget(
    Element element, {
    required String? routeName,
    required String path,
    required Element? actionableOwner,
    required bool pointerBlocked,
    required _DiscoverySession session,
    Element? parent,
    bool includeInferredInteraction = false,
    bool coveredByOverlay = false,
  }) {
    final widget = element.widget;
    if (widget is CockpitTargetMeta) {
      return _buildTargetFromMeta(
        element,
        meta: widget,
        routeName: routeName,
        path: path,
        parent: parent,
        actionableOwner: actionableOwner,
        pointerBlocked: pointerBlocked,
        coveredByOverlay: coveredByOverlay,
        session: session,
      );
    }

    final resolvedSemantics = cockpitResolveSemanticsTargetInfo(element);
    var semantics = resolvedSemantics?.inheritedFromAncestor == false
        ? resolvedSemantics
        : null;
    var tapHandler = _tapHandlerForElement(element, session);
    var longPressHandler = _longPressHandlerForElement(element);
    var doubleTapHandler = _doubleTapHandlerForElement(element);
    var enterTextHandler = _enterTextHandlerForElement(element);
    var textInputHandler = _textInputHandlerForElement(element);
    final hoverable =
        !pointerBlocked &&
        _hoverableForElement(
          element,
          includeAncestors: includeInferredInteraction,
          session: session,
        );
    if (pointerBlocked) {
      tapHandler = null;
      longPressHandler = null;
      doubleTapHandler = null;
      enterTextHandler = null;
      textInputHandler = null;
    }
    final isTextInput = _editableTextStateForElement(element) != null;
    final gestureTapFallback =
        !pointerBlocked && _supportsGestureTapFallback(widget);
    var gestureCommands = pointerBlocked
        ? const <CockpitCommandType>{}
        : _gestureCommandsForElement(
            element,
            session,
            includeInferredInteraction: includeInferredInteraction,
          );
    final rawDirectHandlers =
        tapHandler != null ||
        longPressHandler != null ||
        doubleTapHandler != null ||
        enterTextHandler != null ||
        textInputHandler != null ||
        gestureTapFallback ||
        gestureCommands.isNotEmpty;
    final isDragOnlyGestureWrapper =
        (widget is GestureDetector || widget is RawGestureDetector) &&
        tapHandler == null &&
        longPressHandler == null &&
        doubleTapHandler == null &&
        gestureCommands.isNotEmpty &&
        !_hasPrimaryNonDragCommand(gestureCommands);
    if (isDragOnlyGestureWrapper) {
      // A drag/swipe-only GestureDetector shares its child's RenderObject, so
      // debugSemantics with inheritedFromAncestor == false can reflect a
      // descendant Checkbox/InkWell rather than this wrapper. Only accept
      // semantics explicitly inherited from an enclosing Semantics wrapper
      // (such as BrandSlider).
      semantics =
          resolvedSemantics != null &&
              resolvedSemantics.inheritedFromAncestor &&
              !resolvedSemantics.isRouteScope &&
              resolvedSemantics.tightlyWraps(
                element,
                elementBounds: _globalBoundsFor(element, session),
              )
          ? resolvedSemantics
          : null;
    } else if (semantics == null &&
        resolvedSemantics != null &&
        resolvedSemantics.inheritedFromAncestor &&
        rawDirectHandlers &&
        !resolvedSemantics.isRouteScope &&
        resolvedSemantics.tightlyWraps(
          element,
          elementBounds: _globalBoundsFor(element, session),
        )) {
      semantics = resolvedSemantics;
    }
    final control = _controlStateForElement(
      element,
      semantics: semantics,
      hasDirectHandlers: rawDirectHandlers,
      session: session,
    );
    final enabled = control?.enabled != false;
    final writable = !pointerBlocked && enabled && control?.readOnly != true;
    final activatable =
        !pointerBlocked && !(isTextInput && control?.readOnly == true);
    final increaseHandler = enabled && !pointerBlocked
        ? _sliderAdjustmentHandlerForElement(element, increase: true)
        : null;
    final decreaseHandler = enabled && !pointerBlocked
        ? _sliderAdjustmentHandlerForElement(element, increase: false)
        : null;
    if (!enabled) {
      tapHandler = null;
      longPressHandler = null;
      doubleTapHandler = null;
      gestureCommands = const <CockpitCommandType>{};
    }
    if (!activatable) {
      tapHandler = null;
      longPressHandler = null;
      doubleTapHandler = null;
      gestureCommands = gestureCommands
          .where(
            (command) => _controlAllowsCommand(
              command,
              enabled: enabled,
              writable: writable,
              activatable: activatable,
            ),
          )
          .toSet();
    }
    if (!writable) {
      enterTextHandler = null;
      textInputHandler = null;
    }
    final hasDirectHandlers =
        tapHandler != null ||
        longPressHandler != null ||
        doubleTapHandler != null ||
        enterTextHandler != null ||
        textInputHandler != null ||
        hoverable ||
        gestureCommands.isNotEmpty ||
        increaseHandler != null ||
        decreaseHandler != null ||
        (enabled && gestureTapFallback);
    final supportedCommands = <CockpitCommandType>{
      if (tapHandler != null || (enabled && gestureTapFallback))
        CockpitCommandType.tap,
      if (longPressHandler != null) CockpitCommandType.longPress,
      if (doubleTapHandler != null) CockpitCommandType.doubleTap,
      if (hoverable) CockpitCommandType.hover,
      ...gestureCommands,
      if (increaseHandler != null) CockpitCommandType.increase,
      if (decreaseHandler != null) CockpitCommandType.decrease,
      if (enterTextHandler != null || textInputHandler != null)
        CockpitCommandType.enterText,
      if (textInputHandler != null) ...<CockpitCommandType>{
        CockpitCommandType.focusTextInput,
        CockpitCommandType.setTextEditingValue,
        CockpitCommandType.sendTextInputAction,
        CockpitCommandType.copyText,
        if (writable) ...<CockpitCommandType>{
          CockpitCommandType.eraseText,
          CockpitCommandType.pasteText,
        },
      },
      if (semantics != null)
        ...semantics.supportedCommands.where(
          (command) => _controlAllowsCommand(
            command,
            enabled: enabled,
            writable: writable,
            activatable: activatable,
          ),
        ),
    };
    final typeName = _publicTypeNameForElement(element, session);

    if (actionableOwner != null) {
      final canExposePassiveSelectorNode =
          !pointerBlocked &&
          _isPassiveSelectorNode(element) &&
          supportedCommands.isEmpty &&
          control == null;
      if (pointerBlocked ||
          (!canExposePassiveSelectorNode &&
              !_isIndependentNestedControl(
                actionableOwner.widget,
                element.widget,
                control,
              ) &&
              !_isIndependentCustomNestedControl(
                actionableOwner,
                element,
                supportedCommands,
                session,
              ))) {
        return null;
      }
    }

    if (!hasDirectHandlers &&
        supportedCommands.isNotEmpty &&
        _shouldDeferSemanticsOnlyCandidate(element, semantics, session)) {
      return null;
    }

    if (supportedCommands.isNotEmpty || control != null) {
      final metadata = _extractInteractiveMetadata(
        element,
        semantics: semantics,
        isTextInput: isTextInput,
        session: session,
      );
      if (pointerBlocked &&
          supportedCommands.isEmpty &&
          !_hasAnyMetadata(metadata)) {
        return null;
      }
      final promotedOwner = _promoteCustomWidgetOwner(
        element,
        session,
        supportedCommands: supportedCommands,
        control: control,
      );
      final keyValue = metadata.keyValue ?? promotedOwner?.keyValue;
      final semanticId = metadata.semanticId ?? promotedOwner?.semanticId;
      final explicitRole =
          semantics?.inferredRole ??
          promotedOwner?.role ??
          (supportedCommands.contains(CockpitCommandType.tap) &&
                  _wrapsTabItem(element)
              ? 'tab'
              : null);
      final textParts = <String>{
        ..._locatorTextParts(element, primaryText: metadata.text),
        if (metadata.externalLabel != null &&
            metadata.externalLabel != metadata.text)
          metadata.externalLabel!,
      };
      final scrollableMetadata = _scrollableMetadataForElement(
        element,
        session,
      );
      return CockpitTarget(
        registrationId: _registrationId(
          routeName: routeName,
          path: path,
          typeName: typeName,
          bestLabel: isTextInput
              ? _inputLabelForElement(element, session) ??
                    metadata.externalLabel ??
                    metadata.displayLabel
              : metadata.displayLabel ?? promotedOwner?.keyValue,
        ),
        cockpitId: _firstNonEmpty(<String?>[semanticId, keyValue]),
        semanticId: semanticId,
        keyValue: keyValue,
        text: metadata.text,
        textParts: textParts,
        tooltip: metadata.tooltip,
        typeName: typeName,
        role: explicitRole,
        path: _locatorPathForElement(element, session),
        scrollablePath: scrollableMetadata.path,
        scrollableKeyValue: scrollableMetadata.keyValue,
        scrollableTypeName: scrollableMetadata.typeName,
        routeName: routeName ?? '',
        coveredByOverlay: coveredByOverlay,
        supportedCommands: supportedCommands,
        control: control,
        locatorAncestors: _extractLocatorAncestors(
          element,
          routeName: routeName,
          session: session,
          parent: parent,
        ),
        onTap: tapHandler,
        onLongPress: longPressHandler,
        onDoubleTap: doubleTapHandler,
        onEnterText: enterTextHandler,
        onTextInput: textInputHandler,
        onSemanticTap: enabled
            ? semantics?.actionHandler(SemanticsAction.tap)
            : null,
        onSemanticLongPress: enabled
            ? semantics?.actionHandler(SemanticsAction.longPress)
            : null,
        onSemanticShowOnScreen: semantics?.actionHandler(
          SemanticsAction.showOnScreen,
        ),
        onSemanticIncrease:
            increaseHandler ??
            (enabled
                ? semantics?.actionHandler(SemanticsAction.increase)
                : null),
        onSemanticDecrease:
            decreaseHandler ??
            (enabled
                ? semantics?.actionHandler(SemanticsAction.decrease)
                : null),
        onSemanticDismiss: enabled
            ? semantics?.actionHandler(SemanticsAction.dismiss)
            : null,
        onSemanticEnterText:
            !writable ||
                semantics == null ||
                !semantics.supports(SemanticsAction.setText)
            ? null
            : (() {
                final targetSemantics = semantics!;
                return (String text) => targetSemantics.performAction(
                  SemanticsAction.setText,
                  text,
                );
              })(),
        onSemanticTextInput:
            !writable ||
                semantics == null ||
                !semantics.supports(SemanticsAction.setText)
            ? null
            : (() {
                final targetSemantics = semantics!;
                return (CockpitTextInputRequest request) {
                  final text =
                      request.text ?? (request.clearExisting ? '' : null);
                  if (text != null) {
                    targetSemantics.performAction(
                      SemanticsAction.setText,
                      text,
                    );
                  }
                };
              })(),
        diagnosticNodeProvider: () => element,
        geometryProvider: () =>
            CockpitTargetGeometryResolver.maybeFromElement(element),
      );
    }

    final metadata = _extractPassiveMetadata(
      element,
      semantics: semantics,
      session: session,
    );
    if (!_hasAnyMetadata(metadata)) {
      return null;
    }
    if (_shouldDeferPassiveCandidate(element, semantics, session)) {
      return null;
    }

    final scrollableMetadata = _scrollableMetadataForElement(element, session);
    return CockpitTarget(
      registrationId: _registrationId(
        routeName: routeName,
        path: path,
        typeName: typeName,
        bestLabel: metadata.displayLabel,
      ),
      cockpitId: _firstNonEmpty(<String?>[
        metadata.semanticId,
        metadata.keyValue,
      ]),
      semanticId: metadata.semanticId,
      keyValue: metadata.keyValue,
      text: metadata.text,
      tooltip: metadata.tooltip,
      typeName: typeName,
      path: _locatorPathForElement(element, session),
      scrollablePath: scrollableMetadata.path,
      scrollableKeyValue: scrollableMetadata.keyValue,
      scrollableTypeName: scrollableMetadata.typeName,
      routeName: routeName ?? '',
      coveredByOverlay: coveredByOverlay,
      locatorAncestors: _extractLocatorAncestors(
        element,
        routeName: routeName,
        session: session,
        parent: parent,
      ),
      diagnosticNodeProvider: () => element,
      geometryProvider: () =>
          CockpitTargetGeometryResolver.maybeFromElement(element),
    );
  }

  CockpitTarget? _buildTargetFromMeta(
    Element element, {
    required CockpitTargetMeta meta,
    required String? routeName,
    required String path,
    required Element? parent,
    required Element? actionableOwner,
    required bool pointerBlocked,
    required bool coveredByOverlay,
    required _DiscoverySession session,
  }) {
    final role = _normalizeText(meta.role);
    final canonicalRole = role == null ? null : cockpitCanonicalRole(role);
    final isContainerMeta =
        canonicalRole != null && _containerMetaRoles.contains(canonicalRole);
    final isControlMetaRole =
        canonicalRole != null && _controlMetaRoles.contains(canonicalRole);
    final hasMetaHandlers =
        meta.onTap != null ||
        meta.onLongPress != null ||
        meta.onDoubleTap != null ||
        meta.onIncrease != null ||
        meta.onDecrease != null ||
        meta.onDismiss != null;
    final hasMetaControlState =
        meta.enabled != null ||
        meta.selected != null ||
        meta.checked != null ||
        meta.value != null;
    final metaId = _normalizeText(meta.id);
    final label = _normalizeText(meta.label);
    final hint = _normalizeText(meta.hint);
    final valueText = _normalizeText(meta.value?.toString());
    final keyValue = _keyValueForElement(element);
    final hasAnyMetaSignal =
        metaId != null ||
        role != null ||
        label != null ||
        hint != null ||
        valueText != null ||
        hasMetaHandlers ||
        hasMetaControlState ||
        meta.supportedCommands.isNotEmpty ||
        keyValue != null;
    if (!hasAnyMetaSignal) {
      return null;
    }

    final wrappedControl =
        !isContainerMeta &&
            (isControlMetaRole || role == null) &&
            !hasMetaHandlers
        ? _singleWrappedControlTarget(
            element,
            routeName: routeName,
            path: path,
            pointerBlocked: pointerBlocked,
            coveredByOverlay: coveredByOverlay,
            session: session,
          )
        : null;
    final wrapped = wrappedControl?.target;
    final childEnabled = wrapped?.control?.enabled ?? true;
    final enabled = hasMetaHandlers
        ? (meta.enabled ?? true)
        : (meta.enabled ?? true) && childEnabled;
    final allowActions = enabled && !pointerBlocked;
    final supportedCommands = <CockpitCommandType>{
      if (allowActions) ...meta.supportedCommands,
      if (allowActions && wrapped != null) ...wrapped.supportedCommands,
      if (allowActions && meta.onTap != null) CockpitCommandType.tap,
      if (allowActions && meta.onLongPress != null)
        CockpitCommandType.longPress,
      if (allowActions && meta.onDoubleTap != null)
        CockpitCommandType.doubleTap,
      if (allowActions && meta.onIncrease != null) CockpitCommandType.increase,
      if (allowActions && meta.onDecrease != null) CockpitCommandType.decrease,
      if (allowActions && meta.onDismiss != null) CockpitCommandType.dismiss,
    };

    if (actionableOwner != null &&
        (pointerBlocked ||
            (supportedCommands.isEmpty &&
                !hasMetaControlState &&
                wrapped?.control == null))) {
      return null;
    }

    if (wrappedControl != null) {
      session.absorbedMetaElements.add(wrappedControl.element);
    }

    final mergedControl = hasMetaControlState || wrapped?.control != null
        ? CockpitControlState(
            enabled: enabled,
            selected: meta.selected ?? wrapped?.control?.selected,
            checked: meta.checked ?? wrapped?.control?.checked,
            focused: wrapped?.control?.focused ?? false,
            readOnly: wrapped?.control?.readOnly ?? false,
            obscured: wrapped?.control?.obscured ?? false,
            value: meta.value ?? wrapped?.control?.value,
          )
        : (!isContainerMeta && supportedCommands.isNotEmpty)
        ? CockpitControlState(enabled: enabled)
        : null;
    final effectiveKeyValue = _firstNonEmpty(<String?>[
      keyValue,
      wrapped?.keyValue,
    ]);
    final cockpitId = _firstNonEmpty(<String?>[
      metaId,
      wrapped?.cockpitId,
      effectiveKeyValue,
    ]);
    final semanticId = _firstNonEmpty(<String?>[
      metaId,
      wrapped?.semanticId,
      effectiveKeyValue,
    ]);
    final text = _firstNonEmpty(<String?>[label, valueText, wrapped?.text]);
    final textParts = <String>{
      if (valueText != null && valueText != text) valueText,
      if (wrapped?.text != null && wrapped!.text != text) wrapped.text!,
      if (wrapped != null) ...wrapped.textParts.where((part) => part != text),
      if (!isContainerMeta) ..._locatorTextParts(element, primaryText: text),
    };
    final typeName = _typeNameFor(element, session);
    final scrollableMetadata = _scrollableMetadataForElement(element, session);
    return CockpitTarget(
      registrationId: _registrationId(
        routeName: routeName,
        path: path,
        typeName: typeName,
        bestLabel: _firstNonEmpty(<String?>[
          metaId,
          label,
          effectiveKeyValue,
          valueText,
          wrapped?.displayLabel,
        ]),
      ),
      cockpitId: cockpitId,
      semanticId: semanticId,
      keyValue: effectiveKeyValue,
      text: text,
      textParts: textParts,
      tooltip: _firstNonEmpty(<String?>[hint, wrapped?.tooltip]),
      typeName: typeName,
      role: role ?? wrapped?.role,
      path: _locatorPathForElement(element, session),
      scrollablePath: scrollableMetadata.path ?? wrapped?.scrollablePath,
      scrollableKeyValue:
          scrollableMetadata.keyValue ?? wrapped?.scrollableKeyValue,
      scrollableTypeName:
          scrollableMetadata.typeName ?? wrapped?.scrollableTypeName,
      routeName: routeName ?? '',
      coveredByOverlay: coveredByOverlay,
      supportedCommands: supportedCommands,
      control: mergedControl,
      locatorAncestors: _extractLocatorAncestors(
        element,
        routeName: routeName,
        session: session,
        parent: parent,
      ),
      onTap: allowActions ? (meta.onTap ?? wrapped?.onTap) : null,
      onLongPress: allowActions
          ? (meta.onLongPress ?? wrapped?.onLongPress)
          : null,
      onDoubleTap: allowActions
          ? (meta.onDoubleTap ?? wrapped?.onDoubleTap)
          : null,
      onEnterText: allowActions ? wrapped?.onEnterText : null,
      onTextInput: allowActions ? wrapped?.onTextInput : null,
      onSemanticTap: allowActions ? wrapped?.onSemanticTap : null,
      onSemanticLongPress: allowActions ? wrapped?.onSemanticLongPress : null,
      onSemanticEnterText: allowActions ? wrapped?.onSemanticEnterText : null,
      onSemanticTextInput: allowActions ? wrapped?.onSemanticTextInput : null,
      onSemanticShowOnScreen: wrapped?.onSemanticShowOnScreen,
      onSemanticIncrease: allowActions
          ? (meta.onIncrease ?? wrapped?.onSemanticIncrease)
          : null,
      onSemanticDecrease: allowActions
          ? (meta.onDecrease ?? wrapped?.onSemanticDecrease)
          : null,
      onSemanticDismiss: allowActions
          ? (meta.onDismiss ?? wrapped?.onSemanticDismiss)
          : null,
      diagnosticNodeProvider:
          wrapped?.diagnosticNodeProvider ?? (() => element),
      geometryProvider:
          wrapped?.geometryProvider ??
          (() => CockpitTargetGeometryResolver.maybeFromElement(element)),
    );
  }

  ({Element element, CockpitTarget target})? _singleWrappedControlTarget(
    Element metaElement, {
    required String? routeName,
    required String path,
    required bool pointerBlocked,
    required bool coveredByOverlay,
    required _DiscoverySession session,
  }) {
    const maxVisited = 64;
    var visited = 0;
    ({Element element, CockpitTarget target})? found;
    var aborted = false;

    void visit(Element node, Element parent, String nodePath) {
      if (aborted || visited >= maxVisited || !node.mounted) {
        return;
      }
      visited += 1;
      if (node.widget is CockpitTargetMeta) {
        aborted = true;
        return;
      }
      final candidate = _buildTarget(
        node,
        routeName: routeName,
        path: nodePath,
        parent: parent,
        actionableOwner: null,
        pointerBlocked: pointerBlocked,
        coveredByOverlay: coveredByOverlay,
        session: session,
      );
      if (candidate != null &&
          (candidate.supportedCommands.isNotEmpty ||
              candidate.control != null)) {
        if (found != null) {
          aborted = true;
          return;
        }
        found = (element: node, target: candidate);
        return;
      }
      var childIndex = 0;
      node.visitChildElements((child) {
        visit(child, node, '$nodePath.$childIndex');
        childIndex += 1;
      });
    }

    var childIndex = 0;
    metaElement.visitChildElements((child) {
      visit(child, metaElement, '$path.$childIndex');
      childIndex += 1;
    });
    return aborted ? null : found;
  }

  CockpitTarget _copyWithVisibility(
    CockpitTarget target, {
    required bool isVisible,
  }) {
    return CockpitTarget(
      registrationId: target.registrationId,
      cockpitId: target.cockpitId,
      semanticId: target.semanticId,
      keyValue: target.keyValue,
      text: target.text,
      textParts: target.textParts,
      tooltip: target.tooltip,
      typeName: target.typeName,
      role: target.role,
      path: target.path,
      scrollablePath: target.scrollablePath,
      scrollableKeyValue: target.scrollableKeyValue,
      scrollableTypeName: target.scrollableTypeName,
      routeName: target.routeName,
      isVisible: isVisible,
      coveredByOverlay: target.coveredByOverlay,
      supportedCommands: target.supportedCommands,
      control: target.control,
      locatorAncestors: target.locatorAncestors,
      onTap: target.onTap,
      onLongPress: target.onLongPress,
      onDoubleTap: target.onDoubleTap,
      onEnterText: target.onEnterText,
      onTextInput: target.onTextInput,
      onSemanticTap: target.onSemanticTap,
      onSemanticLongPress: target.onSemanticLongPress,
      onSemanticEnterText: target.onSemanticEnterText,
      onSemanticTextInput: target.onSemanticTextInput,
      onSemanticShowOnScreen: target.onSemanticShowOnScreen,
      onSemanticIncrease: target.onSemanticIncrease,
      onSemanticDecrease: target.onSemanticDecrease,
      onSemanticDismiss: target.onSemanticDismiss,
      diagnosticNodeProvider: target.diagnosticNodeProvider,
      geometryProvider: target.geometryProvider,
    );
  }

  CockpitWidgetInspection? _inspectWithWidgetAdapters(
    Element element,
    List<CockpitWidgetAdapter> adapters,
    CockpitWidgetAdapterContext context,
  ) {
    for (final adapter in adapters) {
      try {
        if (!adapter.matches(element)) {
          continue;
        }
        final inspection = adapter.inspect(element, context);
        if (inspection != null) {
          return inspection;
        }
      } on Object catch (error) {
        context.events.emit('extension.error', <String, Object?>{
          'component': '${adapter.id}.inspect',
          'code': 'widgetAdapterInspectFailed',
          'message': '$error',
        });
      }
    }
    return null;
  }

  CockpitTarget _applyWidgetInspection(
    Element element, {
    required CockpitTarget? base,
    required CockpitWidgetInspection inspection,
    required String? routeName,
    required String path,
    required Element? parent,
    required bool coveredByOverlay,
    required _DiscoverySession session,
  }) {
    final synthesizedControl =
        inspection.control ??
        ((inspection.enabled != null ||
                inspection.selected != null ||
                inspection.checked != null ||
                inspection.value != null)
            ? CockpitControlState(
                enabled: inspection.enabled ?? base?.control?.enabled ?? true,
                selected: inspection.selected ?? base?.control?.selected,
                checked: inspection.checked == null
                    ? base?.control?.checked
                    : (inspection.checked!
                          ? CockpitCheckState.on
                          : CockpitCheckState.off),
                focused: base?.control?.focused ?? false,
                readOnly: base?.control?.readOnly ?? false,
                obscured: base?.control?.obscured ?? false,
                value: inspection.value ?? base?.control?.value,
              )
            : base?.control);
    final mergedCommands = <CockpitCommandType>{
      ...?base?.supportedCommands,
      ...inspection.supportedCommands,
    };
    final textValue = inspection.value ?? inspection.label ?? base?.text;
    final textParts = <String>{
      ...?base?.textParts,
      if (inspection.label != null && inspection.label!.isNotEmpty)
        inspection.label!,
      if (inspection.value != null && inspection.value!.isNotEmpty)
        inspection.value!,
    };
    if (base != null) {
      return CockpitTarget(
        registrationId: base.registrationId,
        cockpitId: base.cockpitId,
        semanticId: base.semanticId,
        keyValue: base.keyValue,
        text: textValue,
        textParts: textParts,
        tooltip: inspection.hint ?? base.tooltip,
        typeName: base.typeName,
        role: inspection.role ?? base.role,
        path: base.path,
        scrollablePath: base.scrollablePath,
        scrollableKeyValue: base.scrollableKeyValue,
        scrollableTypeName: base.scrollableTypeName,
        routeName: base.routeName,
        isVisible: base.isVisible,
        coveredByOverlay: base.coveredByOverlay,
        supportedCommands: mergedCommands,
        control: synthesizedControl,
        locatorAncestors: base.locatorAncestors,
        onTap: base.onTap,
        onLongPress: base.onLongPress,
        onDoubleTap: base.onDoubleTap,
        onEnterText: base.onEnterText,
        onTextInput: base.onTextInput,
        onSemanticTap: base.onSemanticTap,
        onSemanticLongPress: base.onSemanticLongPress,
        onSemanticEnterText: base.onSemanticEnterText,
        onSemanticTextInput: base.onSemanticTextInput,
        onSemanticShowOnScreen: base.onSemanticShowOnScreen,
        onSemanticIncrease: base.onSemanticIncrease,
        onSemanticDecrease: base.onSemanticDecrease,
        onSemanticDismiss: base.onSemanticDismiss,
        diagnosticNodeProvider: base.diagnosticNodeProvider,
        geometryProvider: base.geometryProvider,
      );
    }

    final typeName = _publicTypeNameForElement(element, session);
    final keyValue = _keyValueForElement(element);
    final scrollableMetadata = _scrollableMetadataForElement(element, session);
    return CockpitTarget(
      registrationId: _registrationId(
        routeName: routeName,
        path: path,
        typeName: typeName,
        bestLabel: _firstNonEmpty(<String?>[
          keyValue,
          inspection.label,
          inspection.value,
        ]),
      ),
      cockpitId: keyValue,
      keyValue: keyValue,
      text: textValue,
      textParts: textParts,
      tooltip: inspection.hint,
      typeName: typeName,
      role: inspection.role,
      path: _locatorPathForElement(element, session),
      scrollablePath: scrollableMetadata.path,
      scrollableKeyValue: scrollableMetadata.keyValue,
      scrollableTypeName: scrollableMetadata.typeName,
      routeName: routeName ?? '',
      coveredByOverlay: coveredByOverlay,
      supportedCommands: mergedCommands,
      control: synthesizedControl,
      locatorAncestors: _extractLocatorAncestors(
        element,
        routeName: routeName,
        session: session,
        parent: parent,
      ),
      diagnosticNodeProvider: () => element,
      geometryProvider: () =>
          CockpitTargetGeometryResolver.maybeFromElement(element),
    );
  }

  CockpitTarget _buildVirtualTarget(
    Element element, {
    required CockpitWidgetVirtualTarget virtualTarget,
    required String? routeName,
    required String path,
    required bool coveredByOverlay,
    required Rect? effectiveViewport,
    required List<CockpitSnapshotAncestor> ancestors,
  }) {
    final typeName = virtualTarget.role ?? 'virtualTarget';
    final textValue = virtualTarget.value ?? virtualTarget.label;
    final control = virtualTarget.control != null
        ? CockpitControlState(
            enabled: virtualTarget.enabled ?? virtualTarget.control!.enabled,
            selected: virtualTarget.selected ?? virtualTarget.control!.selected,
            checked: virtualTarget.control!.checked,
            focused: virtualTarget.control!.focused,
            readOnly: virtualTarget.control!.readOnly,
            obscured: virtualTarget.control!.obscured,
            value: virtualTarget.value ?? virtualTarget.control!.value,
          )
        : (virtualTarget.value != null ||
              virtualTarget.enabled != null ||
              virtualTarget.selected != null)
        ? CockpitControlState(
            enabled: virtualTarget.enabled ?? true,
            selected: virtualTarget.selected,
            value: virtualTarget.value,
          )
        : null;
    final rect = virtualTarget.bounds;
    final isVisible = effectiveViewport == null
        ? true
        : _rectHasMeaningfulExposure(
            rect,
            effectiveViewport,
            strictVisibility:
                virtualTarget.supportedCommands.isEmpty && control == null,
          );
    return CockpitTarget(
      registrationId: _registrationId(
        routeName: routeName,
        path: '$path.virtual.${virtualTarget.id}',
        typeName: typeName,
        bestLabel: virtualTarget.id,
      ),
      cockpitId: virtualTarget.id,
      semanticId: virtualTarget.id,
      text: textValue,
      textParts: <String>{
        if (virtualTarget.label != null && virtualTarget.label!.isNotEmpty)
          virtualTarget.label!,
        if (virtualTarget.value != null && virtualTarget.value!.isNotEmpty)
          virtualTarget.value!,
      },
      typeName: typeName,
      role: virtualTarget.role,
      path: '$path.virtual.${virtualTarget.id}',
      routeName: routeName ?? '',
      isVisible: isVisible,
      coveredByOverlay: coveredByOverlay,
      supportedCommands: virtualTarget.supportedCommands,
      control: control,
      locatorAncestors: ancestors,
      diagnosticNodeProvider: () => element,
      geometryProvider: () {
        final owner = CockpitTargetGeometryResolver.maybeFromElement(element);
        if (owner == null) {
          return null;
        }
        return CockpitTargetGeometry(
          left: rect.left,
          top: rect.top,
          width: rect.width,
          height: rect.height,
          viewportLeft: owner.viewportLeft,
          viewportTop: owner.viewportTop,
          viewportWidth: owner.viewportWidth,
          viewportHeight: owner.viewportHeight,
          viewId: owner.viewId,
        );
      },
    );
  }

  bool _rectHasMeaningfulExposure(
    Rect bounds,
    Rect effectiveViewport, {
    required bool strictVisibility,
  }) {
    if (bounds.isEmpty || !bounds.overlaps(effectiveViewport)) {
      return false;
    }
    final intersection = bounds.intersect(effectiveViewport);
    if (intersection.isEmpty) {
      return false;
    }
    final widthRatio = intersection.width / bounds.width;
    final heightRatio = intersection.height / bounds.height;
    final requiredHeightRatio = strictVisibility ? 0.8 : 0.5;
    return widthRatio >= 0.5 && heightRatio >= requiredHeightRatio;
  }

  bool _isControlTarget(CockpitTarget? target) =>
      target != null &&
      (target.control != null || target.supportedCommands.isNotEmpty);

  /// Keeps the public text element addressable when an outer control owns the
  /// interaction. Flutter's official text selectors resolve the descendant
  /// element directly, while the outer button/tab owns the actual tap. If we
  /// drop this node during discovery, selector probes and snapshots disagree:
  /// `Text["4h"]` can work but the same target is absent from `snapshot()`.
  ///
  /// Only concrete text widgets are exposed here. They never receive action
  /// capabilities; the parent control remains the sole executable target.
  bool _isPassiveSelectorNode(Element element) {
    if (element.widget is! Text && element.widget is! RichText) {
      return false;
    }
    return _passiveTextForElement(element)?.isNotEmpty == true;
  }

  bool _hasPrimaryNonDragCommand(Set<CockpitCommandType> commands) =>
      commands.any(
        const <CockpitCommandType>{
          CockpitCommandType.tap,
          CockpitCommandType.longPress,
          CockpitCommandType.doubleTap,
          CockpitCommandType.enterText,
          CockpitCommandType.focusTextInput,
          CockpitCommandType.setTextEditingValue,
          CockpitCommandType.sendTextInputAction,
          CockpitCommandType.increase,
          CockpitCommandType.decrease,
          CockpitCommandType.dismiss,
        }.contains,
      );

  bool _ownsDescendantScope(
    Widget widget,
    Set<CockpitCommandType> commands,
    CockpitControlState? control,
  ) {
    if (_controlOwnsSubtree(widget, control)) {
      return true;
    }
    if (!_hasOwnedInteraction(commands)) {
      return false;
    }
    // A swipe/drag-only gesture wrapper (such as a swipe-to-delete row) does
    // not own nested tap/text/control descendants; its own internal
    // RawGestureDetector and Listener are already suppressed as plumbing.
    if (widget is GestureDetector || widget is RawGestureDetector) {
      return _hasPrimaryNonDragCommand(commands);
    }
    return true;
  }

  bool _hasOwnedInteraction(Set<CockpitCommandType> commands) => commands.any(
    const <CockpitCommandType>{
      CockpitCommandType.tap,
      CockpitCommandType.enterText,
      CockpitCommandType.focusTextInput,
      CockpitCommandType.setTextEditingValue,
      CockpitCommandType.sendTextInputAction,
      CockpitCommandType.longPress,
      CockpitCommandType.doubleTap,
      CockpitCommandType.drag,
      CockpitCommandType.fling,
      CockpitCommandType.swipe,
      CockpitCommandType.pinchZoom,
      CockpitCommandType.rotate,
      CockpitCommandType.panZoom,
      CockpitCommandType.multiTouch,
      CockpitCommandType.increase,
      CockpitCommandType.decrease,
      CockpitCommandType.dismiss,
    }.contains,
  );

  bool _controlOwnsSubtree(Widget widget, CockpitControlState? control) {
    if (control == null) return false;
    return widget is ButtonStyleButton ||
        widget is IconButton ||
        widget is FloatingActionButton ||
        widget is ListTile ||
        widget is ActionChip ||
        widget is ChoiceChip ||
        widget is FilterChip ||
        widget is InputChip ||
        widget is Checkbox ||
        widget is CheckboxListTile ||
        widget is Switch ||
        widget is SwitchListTile ||
        widget is Radio ||
        widget is RadioListTile ||
        widget is Slider ||
        widget is RangeSlider ||
        widget is PopupMenuButton<Object?> ||
        widget is DropdownButton<Object?> ||
        widget is DropdownButtonFormField<Object?> ||
        widget is TextField ||
        widget is TextFormField ||
        widget is EditableText ||
        widget is CupertinoButton ||
        widget is CupertinoListTile ||
        widget is CupertinoCheckbox ||
        widget is CupertinoSwitch ||
        widget is CupertinoRadio<Object?> ||
        widget is CupertinoSlider ||
        widget is CupertinoTextField ||
        widget is CupertinoSearchTextField;
  }

  bool _isIndependentNestedControl(
    Widget owner,
    Widget candidate,
    CockpitControlState? control,
  ) {
    if (!_controlOwnsSubtree(candidate, control)) {
      return false;
    }
    return !_isFrameworkPlumbingPair(owner, candidate);
  }

  /// Known framework wrapper/inner pairs where the inner element implements
  /// the outer control's own interaction.
  bool _isFrameworkPlumbingPair(Widget owner, Widget candidate) {
    if ((owner is IconButton || owner is FloatingActionButton) &&
        candidate is ButtonStyleButton) {
      return true;
    }
    if ((owner is TextField ||
            owner is TextFormField ||
            owner is CupertinoTextField ||
            owner is CupertinoSearchTextField) &&
        candidate is EditableText) {
      return true;
    }
    if (owner is CupertinoSearchTextField && candidate is CupertinoTextField) {
      return true;
    }
    if (owner is CheckboxListTile && candidate is Checkbox) {
      return true;
    }
    if (owner is SwitchListTile && candidate is Switch) {
      return true;
    }
    if (owner is RadioListTile && candidate is Radio) {
      return true;
    }
    if (owner is DropdownButtonFormField<Object?> &&
        candidate is DropdownButton<Object?>) {
      return true;
    }
    return false;
  }

  /// Keeps custom interactive controls nested inside an actionable container.
  ///
  /// Framework plumbing — an InkWell, GestureDetector, or hover surface
  /// spanning the parent's whole area — implements the parent's own
  /// interaction and must stay hidden. A smaller region carrying its own
  /// interaction plus one addressable signal (a trailing chip inside a
  /// tappable card, a custom icon button inside a row) is a separate control
  /// the caller can target directly, whatever widget types built it.
  bool _isIndependentCustomNestedControl(
    Element owner,
    Element element,
    Set<CockpitCommandType> supportedCommands,
    _DiscoverySession session,
  ) {
    if (_isFrameworkPlumbingPair(owner.widget, element.widget)) {
      return false;
    }
    if (!_hasOwnedInteraction(supportedCommands)) {
      return false;
    }
    if (!_hasAddressableSignal(element, session)) {
      return false;
    }
    // Generic gesture primitives without their own key are the owner's own
    // implementation surface — an IconButton reaches its InkWell and inner
    // GestureDetector — not separately authored controls.
    final widget = element.widget;
    final isGenericGesturePrimitive =
        widget is GestureDetector ||
        widget is InkResponse ||
        widget is MouseRegion ||
        widget is Listener;
    if (isGenericGesturePrimitive && _keyValueForElement(element) == null) {
      return false;
    }
    // A Cupertino segmented control owns every interaction inside a segment;
    // its keyed gesture leaves route taps to onValueChanged, so they stay
    // plumbing even when they carry their own key and callback.
    final ownerSegment = _cupertinoSegmentControlAncestor(owner, session);
    if (ownerSegment != null &&
        identical(
          ownerSegment,
          _cupertinoSegmentControlAncestor(element, session),
        )) {
      return false;
    }
    // The same tap callback proves the inner surface forwards the owner's
    // interaction rather than wiring its own.
    final ownerTap = _tapHandlerForElement(owner, session);
    final elementTap = _tapHandlerForElement(element, session);
    if (ownerTap != null &&
        elementTap != null &&
        identical(ownerTap, elementTap)) {
      return false;
    }
    return _occupiesDistinctNestedRegion(owner, element, session);
  }

  bool _hasAddressableSignal(Element element, _DiscoverySession session) {
    return _keyValueForElement(element) != null ||
        _semanticIdForElement(element, session) != null ||
        _tooltipForElement(element, session) != null ||
        _passiveTextForElement(element)?.isNotEmpty == true;
  }

  /// Whether [element] covers a strict sub-region of [owner], distinguishing
  /// a genuinely nested control from plumbing that mirrors the owner's own
  /// hit area.
  bool _occupiesDistinctNestedRegion(
    Element owner,
    Element element,
    _DiscoverySession session,
  ) {
    final ownerBounds = _globalBoundsFor(owner, session);
    final elementBounds = _globalBoundsFor(element, session);
    if (ownerBounds == null || elementBounds == null) {
      return false;
    }
    final ownerArea = ownerBounds.width * ownerBounds.height;
    if (ownerArea <= 0) {
      return false;
    }
    final elementArea = elementBounds.width * elementBounds.height;
    return elementArea <= ownerArea * 0.85;
  }

  bool _controlAllowsCommand(
    CockpitCommandType command, {
    required bool enabled,
    required bool writable,
    required bool activatable,
  }) {
    if (!enabled && command != CockpitCommandType.showOnScreen) {
      return false;
    }
    if (!writable &&
        const <CockpitCommandType>{
          CockpitCommandType.enterText,
          CockpitCommandType.eraseText,
          CockpitCommandType.pasteText,
          CockpitCommandType.setTextEditingValue,
          CockpitCommandType.sendTextInputAction,
        }.contains(command)) {
      return false;
    }
    if (!activatable &&
        const <CockpitCommandType>{
          CockpitCommandType.tap,
          CockpitCommandType.longPress,
          CockpitCommandType.doubleTap,
        }.contains(command)) {
      return false;
    }
    return true;
  }

  bool _supportsGestureTapFallback(Widget widget) {
    if (widget is PopupMenuButton<Object?>) {
      return widget.enabled;
    }
    if (widget is DropdownButton<Object?>) {
      return widget.items?.isNotEmpty == true && widget.onChanged != null;
    }
    if (widget is DropdownButtonFormField<Object?>) {
      return widget.enabled;
    }
    return false;
  }

  CockpitSemanticActionHandler? _sliderAdjustmentHandlerForElement(
    Element element, {
    required bool increase,
  }) {
    // A Semantics container is often the stable locator while the actual
    // Slider is its child. Resolve that public control without requiring an
    // application key on the Slider itself; this keeps increase/decrease
    // source-faithful and avoids depending on a merged semantics node.
    final widget = _sliderWidgetForElement(element);
    if (widget is Slider && widget.onChanged != null) {
      return () {
        final current = widget.value;
        final range = widget.max - widget.min;
        final unit = widget.divisions == null
            ? range * _materialSliderAdjustmentFraction()
            : range / widget.divisions!;
        final next = (current + (increase ? unit : -unit))
            .clamp(widget.min, widget.max)
            .toDouble();
        if (next == current) return;
        widget.onChangeStart?.call(current);
        widget.onChanged!.call(next);
        widget.onChangeEnd?.call(next);
      };
    }
    if (widget is CupertinoSlider && widget.onChanged != null) {
      return () {
        final current = widget.value;
        final range = widget.max - widget.min;
        final unit = widget.divisions == null
            ? range * 0.1
            : range / widget.divisions!;
        final next = (current + (increase ? unit : -unit))
            .clamp(widget.min, widget.max)
            .toDouble();
        if (next == current) return;
        widget.onChangeStart?.call(current);
        widget.onChanged!.call(next);
        widget.onChangeEnd?.call(next);
      };
    }
    return null;
  }

  Widget? _sliderWidgetForElement(Element element) {
    final widget = element.widget;
    if (widget is Slider || widget is CupertinoSlider) {
      return widget;
    }
    if (widget is! Semantics) {
      return null;
    }
    var current = element;
    for (var depth = 0; depth < 32; depth += 1) {
      final children = <Element>[];
      current.visitChildElements((child) {
        if (child.mounted) {
          children.add(child);
        }
      });
      // A Semantics wrapper may add framework-only single-child layers around
      // its real control. Once the chain branches, the semantics node covers
      // a composite surface and must not borrow an arbitrary descendant
      // slider's actions.
      if (children.length != 1) {
        return null;
      }
      current = children.single;
      final childWidget = current.widget;
      if (childWidget is Slider || childWidget is CupertinoSlider) {
        return childWidget;
      }
    }
    return null;
  }

  double _materialSliderAdjustmentFraction() => switch (defaultTargetPlatform) {
    TargetPlatform.iOS || TargetPlatform.macOS => 0.1,
    TargetPlatform.android ||
    TargetPlatform.fuchsia ||
    TargetPlatform.linux ||
    TargetPlatform.windows => 0.05,
  };

  CockpitControlState? _controlStateForElement(
    Element element, {
    required CockpitSemanticsTargetInfo? semantics,
    required bool hasDirectHandlers,
    required _DiscoverySession session,
  }) {
    final widget = element.widget;
    final semanticState = semantics?.control;
    final segmentState =
        _materialSegmentControlStateForElement(element, session) ??
        _cupertinoSegmentControlStateForElement(element, session);
    final delegatedState = hasDirectHandlers
        ? _blockedDescendantSelectionState(element, session)
        : null;
    final editableState = _editableTextStateForElement(element);
    CockpitControlState? directState;

    if (segmentState != null) {
      directState = segmentState;
    } else if (editableState != null) {
      final obscured = editableState.widget.obscureText;
      directState = CockpitControlState(
        enabled: _textInputEnabledForElement(element, session),
        focused: editableState.widget.focusNode.hasFocus,
        readOnly: editableState.widget.readOnly,
        obscured: obscured,
        value: obscured ? null : editableState.widget.controller.text,
      );
    } else if (widget is ButtonStyleButton) {
      directState = CockpitControlState(enabled: widget.enabled);
    } else if (widget is IconButton) {
      directState = CockpitControlState(
        enabled: widget.onPressed != null,
        selected: widget.isSelected,
      );
    } else if (widget is FloatingActionButton) {
      directState = CockpitControlState(enabled: widget.onPressed != null);
    } else if (widget is ListTile) {
      directState = CockpitControlState(
        enabled: widget.enabled,
        selected: widget.selected,
      );
    } else if (widget is ActionChip) {
      directState = CockpitControlState(enabled: widget.isEnabled);
    } else if (widget is ChoiceChip) {
      directState = CockpitControlState(
        enabled: widget.isEnabled,
        selected: widget.selected,
      );
    } else if (widget is FilterChip) {
      directState = CockpitControlState(
        enabled: widget.isEnabled,
        selected: widget.selected,
      );
    } else if (widget is InputChip) {
      directState = CockpitControlState(
        enabled: widget.isEnabled,
        selected: widget.selected,
      );
    } else if (widget is Checkbox) {
      directState = CockpitControlState(
        enabled: widget.onChanged != null,
        checked: _checkState(widget.value),
      );
    } else if (widget is CheckboxListTile) {
      directState = CockpitControlState(
        enabled: (widget.enabled ?? true) && widget.onChanged != null,
        selected: widget.selected,
        checked: _checkState(widget.value),
      );
    } else if (widget is Switch) {
      directState = CockpitControlState(
        enabled: widget.onChanged != null,
        checked: widget.value ? CockpitCheckState.on : CockpitCheckState.off,
      );
    } else if (widget is SwitchListTile) {
      directState = CockpitControlState(
        enabled: widget.onChanged != null,
        checked: widget.value ? CockpitCheckState.on : CockpitCheckState.off,
      );
    } else if (widget is CupertinoCheckbox) {
      directState = CockpitControlState(
        enabled: widget.onChanged != null,
        checked: _checkState(widget.value),
      );
    } else if (widget is CupertinoSwitch) {
      directState = CockpitControlState(
        enabled: widget.onChanged != null,
        checked: widget.value ? CockpitCheckState.on : CockpitCheckState.off,
      );
    } else if (widget is Radio ||
        widget is RadioListTile ||
        widget is CupertinoRadio) {
      directState = _radioControlState(widget, semanticState);
    } else if (widget is Slider) {
      directState = CockpitControlState(
        enabled: widget.onChanged != null,
        value: widget.value,
      );
    } else if (widget is RangeSlider) {
      directState = CockpitControlState(
        enabled: widget.onChanged != null,
        value: <double>[widget.values.start, widget.values.end],
      );
    } else if (widget is CupertinoSlider) {
      directState = CockpitControlState(
        enabled: widget.onChanged != null,
        value: widget.value,
      );
    } else if (widget is PopupMenuButton<Object?>) {
      directState = CockpitControlState(enabled: widget.enabled);
    } else if (widget is DropdownButton<Object?>) {
      directState = CockpitControlState(
        enabled: widget.items?.isNotEmpty == true && widget.onChanged != null,
        value: _jsonSafeControlValue(widget.value),
      );
    } else if (widget is DropdownButtonFormField<Object?>) {
      directState = CockpitControlState(
        enabled: widget.enabled,
        value: _jsonSafeControlValue(widget.initialValue),
      );
    } else if (widget is CupertinoButton) {
      directState = CockpitControlState(enabled: widget.enabled);
    } else if (widget is CupertinoListTile) {
      directState = CockpitControlState(enabled: widget.onTap != null);
    } else if (delegatedState != null) {
      directState = delegatedState;
    } else if (hasDirectHandlers || policy.matchesInteractiveWidget(element)) {
      directState = const CockpitControlState();
    }

    if (directState == null) {
      return semanticState;
    }
    if (semanticState == null) {
      return directState;
    }
    final obscured = directState.obscured || semanticState.obscured;
    return CockpitControlState(
      enabled: directState.enabled,
      selected: directState.selected ?? semanticState.selected,
      checked: directState.checked ?? semanticState.checked,
      focused: directState.focused || semanticState.focused,
      readOnly: directState.readOnly || semanticState.readOnly,
      obscured: obscured,
      value: obscured ? null : directState.value ?? semanticState.value,
    );
  }

  CockpitControlState? _blockedDescendantSelectionState(
    Element element,
    _DiscoverySession session,
  ) {
    var summary = const _DelegatedSelectionSummary();
    element.visitChildElements((child) {
      if (summary.ambiguous) {
        return;
      }
      summary = summary.merge(
        _delegatedSelectionSummary(
          child,
          pointerBlocked: false,
          session: session,
        ),
      );
    });
    return summary.ambiguous ? null : summary.state;
  }

  _DelegatedSelectionSummary _delegatedSelectionSummary(
    Element element, {
    required bool pointerBlocked,
    required _DiscoverySession session,
  }) {
    final cache = pointerBlocked
        ? session.blockedSelectionSummaries
        : session.selectionSummaries;
    final cached = cache[element];
    if (cached != null) {
      return cached;
    }
    if (!element.mounted) {
      return cache[element] = const _DelegatedSelectionSummary();
    }
    if (pointerBlocked) {
      final directState = _selectionStateFromWidget(element.widget);
      if (directState != null) {
        return cache[element] = _DelegatedSelectionSummary(state: directState);
      }
    }

    final blocksChildren =
        pointerBlocked || _blocksPointerForDescendants(element.widget);
    var summary = const _DelegatedSelectionSummary();
    element.visitChildElements((child) {
      if (summary.ambiguous) {
        return;
      }
      summary = summary.merge(
        _delegatedSelectionSummary(
          child,
          pointerBlocked: blocksChildren,
          session: session,
        ),
      );
    });
    cache[element] = summary;
    return summary;
  }

  CockpitControlState? _selectionStateFromWidget(Widget widget) {
    if (widget is Checkbox) {
      return CockpitControlState(checked: _checkState(widget.value));
    }
    if (widget is CheckboxListTile) {
      return CockpitControlState(
        selected: widget.selected,
        checked: _checkState(widget.value),
      );
    }
    if (widget is Switch) {
      return CockpitControlState(
        checked: widget.value ? CockpitCheckState.on : CockpitCheckState.off,
      );
    }
    if (widget is SwitchListTile) {
      return CockpitControlState(
        selected: widget.selected,
        checked: widget.value ? CockpitCheckState.on : CockpitCheckState.off,
      );
    }
    if (widget is CupertinoCheckbox) {
      return CockpitControlState(checked: _checkState(widget.value));
    }
    if (widget is CupertinoSwitch) {
      return CockpitControlState(
        checked: widget.value ? CockpitCheckState.on : CockpitCheckState.off,
      );
    }
    if (widget is Radio ||
        widget is RadioListTile ||
        widget is CupertinoRadio) {
      return _radioControlState(widget, null);
    }
    return null;
  }

  CockpitControlState? _materialSegmentControlStateForElement(
    Element element,
    _DiscoverySession session,
  ) {
    final control = _materialSegmentControlAncestor(element, session);
    if (control == null) return null;
    final widget = control.widget;
    if (widget is! SegmentedButton) return null;
    final matches = widget.segments
        .where(
          (segment) =>
              (segment.label != null &&
                  _elementContainsWidget(element, segment.label!)) ||
              (segment.icon != null &&
                  _elementContainsWidget(element, segment.icon!)),
        )
        .toList(growable: false);
    if (matches.length != 1) return null;
    final segment = matches.single;
    final onSelectionChanged =
        (widget as dynamic).onSelectionChanged as Function?;
    return CockpitControlState(
      enabled: onSelectionChanged != null && segment.enabled,
      selected: widget.selected.contains(segment.value),
      value: _jsonSafeControlValue(segment.value),
    );
  }

  CockpitControlState? _cupertinoSegmentControlStateForElement(
    Element element,
    _DiscoverySession session,
  ) {
    final control = _cupertinoSegmentControlAncestor(element, session);
    if (control == null) return null;
    final widget = control.widget;
    final children = switch (widget) {
      CupertinoSegmentedControl(:final children) => children,
      CupertinoSlidingSegmentedControl(:final children) => children,
      _ => const <Object, Widget>{},
    };
    final matches = children.entries
        .where((entry) => _elementContainsWidget(element, entry.value))
        .toList(growable: false);
    if (matches.length != 1) return null;
    final value = matches.single.key;
    return switch (widget) {
      CupertinoSegmentedControl(:final groupValue, :final disabledChildren) =>
        CockpitControlState(
          enabled: !disabledChildren.contains(value),
          selected: groupValue == value,
          value: _jsonSafeControlValue(value),
        ),
      CupertinoSlidingSegmentedControl(
        :final groupValue,
        :final disabledChildren,
      ) =>
        CockpitControlState(
          enabled: !disabledChildren.contains(value),
          selected: groupValue == value,
          value: _jsonSafeControlValue(value),
        ),
      _ => null,
    };
  }

  CockpitControlState _radioControlState(
    Widget widget,
    CockpitControlState? semantics,
  ) {
    final (
      Object? value,
      Object? groupValue,
      Function? onChanged,
    ) = switch (widget) {
      Radio() => (
        widget.value,
        widget.groupValue,
        (widget as dynamic).onChanged as Function?,
      ),
      RadioListTile() => (
        widget.value,
        widget.groupValue,
        (widget as dynamic).onChanged as Function?,
      ),
      CupertinoRadio() => (
        widget.value,
        widget.groupValue,
        (widget as dynamic).onChanged as Function?,
      ),
      _ => (null, null, null),
    };
    return CockpitControlState(
      enabled: semantics?.enabled ?? onChanged != null,
      checked:
          semantics?.checked ??
          (groupValue == value ? CockpitCheckState.on : CockpitCheckState.off),
      value: _jsonSafeControlValue(value),
    );
  }

  CockpitCheckState _checkState(bool? value) => switch (value) {
    true => CockpitCheckState.on,
    false => CockpitCheckState.off,
    null => CockpitCheckState.mixed,
  };

  bool _textInputEnabledForElement(Element element, _DiscoverySession session) {
    bool? enabled;
    void read(Widget widget) {
      enabled ??= switch (widget) {
        TextField(:final enabled, :final decoration) =>
          enabled ?? decoration?.enabled ?? true,
        TextFormField() => widget.enabled,
        CupertinoTextField(:final enabled) => enabled,
        CupertinoSearchTextField(:final enabled) => enabled ?? true,
        _ => null,
      };
    }

    read(element.widget);
    if (enabled == null) {
      for (final ancestor in _ancestorChainFor(element)) {
        read(ancestor.widget);
        if (enabled != null) {
          break;
        }
      }
    }
    return enabled ?? true;
  }

  Object? _jsonSafeControlValue(Object? value) {
    if (value == null || value is String || value is num || value is bool) {
      return value;
    }
    if (value is Iterable<Object?>) {
      return value.map(_jsonSafeControlValue).toList(growable: false);
    }
    return _normalizeText(value.toString());
  }

  /// Resolves the filtered ancestor list of [element], nearest to root.
  ///
  /// A single ancestor element is shared by all of its descendants, so the
  /// list for an element is derived from its parent's memoized list:
  /// `ancestors(E) = keep(parent) ? [record(parent), ...ancestors(parent)]
  /// : ancestors(parent)`. Records and lists are memoized per discovery
  /// session (keyed by route name, which each record embeds), keeping the
  /// full discovery pass linear instead of quadratic on deep trees.
  List<CockpitSnapshotAncestor> _extractLocatorAncestors(
    Element element, {
    required String? routeName,
    required _DiscoverySession session,
    Element? parent,
  }) {
    final key = (element: element, routeName: routeName);
    final cached = session.locatorAncestorLists[key];
    if (cached != null) {
      return cached;
    }

    // The discovery walk hands us the element-tree parent; once any earlier
    // sibling target memoized its list, this element's list conses onto it
    // without re-walking the ancestor chain.
    if (parent != null) {
      final parentList =
          session.locatorAncestorLists[(element: parent, routeName: routeName)];
      if (parentList != null) {
        final list = _consLocatorAncestor(
          parent,
          parentList,
          routeName: routeName,
          session: session,
        );
        session.locatorAncestorLists[key] = list;
        return list;
      }
    }

    // Cold chain: walk up until the nearest memoized ancestor list,
    // collecting the un-memoized chain (nearest → root). The walk fills
    // every chain member's memo, so it is paid at most once per element.
    // Mirrors _pathNodeForElement.
    final chain = <Element>[element];
    List<CockpitSnapshotAncestor>? base;
    Element? baseParent;
    for (final ancestor in _ancestorChainFor(element)) {
      final hit = session
          .locatorAncestorLists[(element: ancestor, routeName: routeName)];
      if (hit != null) {
        base = hit;
        baseParent = ancestor;
        break;
      }
      chain.add(ancestor);
    }

    // Assemble root → nearest: when a candidate is about to be resolved,
    // [current] already holds its parent's memoized list.
    var current = base ?? const <CockpitSnapshotAncestor>[];
    Element? parentAbove = baseParent;
    for (final candidate in chain.reversed) {
      final list = _consLocatorAncestor(
        parentAbove,
        current,
        routeName: routeName,
        session: session,
      );
      session.locatorAncestorLists[(element: candidate, routeName: routeName)] =
          list;
      current = list;
      parentAbove = candidate;
    }
    return current;
  }

  List<CockpitSnapshotAncestor> _consLocatorAncestor(
    Element? parent,
    List<CockpitSnapshotAncestor> parentList, {
    required String? routeName,
    required _DiscoverySession session,
  }) {
    if (parent == null) {
      return parentList;
    }
    final record = _locatorAncestorRecord(
      parent,
      routeName: routeName,
      session: session,
    );
    if (record == null) {
      return parentList;
    }
    return List<CockpitSnapshotAncestor>.unmodifiable([record, ...parentList]);
  }

  CockpitSnapshotAncestor? _locatorAncestorRecord(
    Element ancestor, {
    required String? routeName,
    required _DiscoverySession session,
  }) {
    final key = (element: ancestor, routeName: routeName);
    if (session.locatorAncestorRecords.containsKey(key)) {
      return session.locatorAncestorRecords[key];
    }
    final record = _buildLocatorAncestorRecord(
      ancestor,
      routeName: routeName,
      session: session,
    );
    session.locatorAncestorRecords[key] = record;
    return record;
  }

  CockpitSnapshotAncestor? _buildLocatorAncestorRecord(
    Element ancestor, {
    required String? routeName,
    required _DiscoverySession session,
  }) {
    final widget = ancestor.widget;
    if (widget is CockpitTargetMeta) {
      final metaId = _normalizeText(widget.id);
      final metaRole = _normalizeText(widget.role);
      final metaLabel = _normalizeText(widget.label);
      final metaHint = _normalizeText(widget.hint);
      final keyValue = _keyValueForElement(ancestor);
      if (metaId == null &&
          metaRole == null &&
          metaLabel == null &&
          metaHint == null &&
          keyValue == null) {
        return null;
      }
      return CockpitSnapshotAncestor(
        typeName: _typeNameFor(ancestor, session),
        role: metaRole,
        cockpitId: _firstNonEmpty(<String?>[metaId, keyValue]),
        semanticId: metaId,
        keyValue: keyValue,
        textPreview: _firstNonEmpty(<String?>[metaLabel, metaHint]),
        tooltip: metaHint,
        routeName: routeName,
        path: _locatorPathForElement(ancestor, session),
      );
    }
    if (widget is Semantics && _isRouteScopeSemanticsWidget(widget)) {
      final label = _normalizeText(widget.properties.label);
      if (label != null) {
        final keyValue = _keyValueForElement(ancestor);
        final semanticId =
            _normalizeText(widget.properties.identifier) ?? label;
        final isDialogScope =
            widget.properties.scopesRoute == true &&
            widget.properties.namesRoute == true;
        return CockpitSnapshotAncestor(
          typeName: _typeNameFor(ancestor, session),
          role: isDialogScope ? 'dialog' : null,
          cockpitId: _firstNonEmpty(<String?>[semanticId, keyValue]),
          semanticId: semanticId,
          keyValue: keyValue,
          textPreview: label,
          tooltip: _normalizeText(widget.properties.tooltip),
          routeName: routeName,
          path: _locatorPathForElement(ancestor, session),
        );
      }
    }
    if (_shouldSkipAncestorElementForLocator(ancestor, session)) {
      return null;
    }
    final semanticId = _semanticIdForElement(ancestor, session);
    final keyValue = _keyValueForElement(ancestor);
    final tooltip = _tooltipForElement(ancestor, session);
    final textPreview = _firstNonEmpty(<String?>[
      _passiveTextForElement(ancestor),
      tooltip,
    ]);
    final hasStableScopeSignal = <String?>[
      semanticId,
      keyValue,
      tooltip,
      textPreview,
    ].any((value) => value != null);
    if (!hasStableScopeSignal && _shouldSkipPathElement(ancestor, session)) {
      return null;
    }
    return CockpitSnapshotAncestor(
      typeName: _typeNameFor(ancestor, session),
      cockpitId: _firstNonEmpty(<String?>[semanticId, keyValue]),
      semanticId: semanticId,
      keyValue: keyValue,
      textPreview: textPreview,
      tooltip: tooltip,
      routeName: routeName,
      path: _locatorPathForElement(ancestor, session),
    );
  }

  bool _shouldSkipAncestorElementForLocator(
    Element ancestor,
    _DiscoverySession session,
  ) {
    final typeName = _typeNameFor(ancestor, session);
    if (typeName.startsWith('_')) {
      return true;
    }
    // Flutter's tooltip plumbing — the RawTooltip core on newer stable
    // channels and the single-visible-tooltip SnapshotWidget dimmer on older
    // ones — is framework implementation detail that varies across supported
    // Flutter versions. The public Tooltip scope already carries the message,
    // so match by name: the widget types themselves are not present on every
    // supported Flutter version.
    if (typeName == 'RawTooltip' || typeName == 'SnapshotWidget') {
      return true;
    }
    // Positioned is a ParentDataWidget, but it is also the branch boundary
    // that explains which Stack layer owns a target. Keep public branching
    // scopes before applying the generic ParentDataWidget noise filter.
    if (cockpitIsLocatorScopeWidget(ancestor.widget)) {
      return false;
    }
    return ancestor.widget is InheritedWidget ||
        ancestor.widget is ParentDataWidget<ParentData> ||
        ancestor.widget is Focus ||
        ancestor.widget is Semantics ||
        ancestor.widget is Listener ||
        ancestor.widget is GestureDetector ||
        ancestor.widget is IgnorePointer ||
        ancestor.widget is MouseRegion ||
        ancestor.widget is ExcludeSemantics ||
        ancestor.widget is MergeSemantics;
  }

  String _locatorPathForElement(Element element, _DiscoverySession session) {
    final cached = session.locatorPaths[element];
    if (cached != null) {
      return cached;
    }
    final segments = _pathNodeForElement(element, session).toSegments();
    final trimmedSegments = _trimMeaningfulPathSegments(segments);
    String result;
    if (trimmedSegments.isEmpty) {
      final fallback = _locatorPathSegment(_typeNameFor(element, session));
      result = fallback == null ? '/target' : '/$fallback';
    } else {
      result = '/${trimmedSegments.join('/')}';
    }
    session.locatorPaths[element] = result;
    return result;
  }

  /// Resolves the root→element locator segments as a shared parent-linked
  /// chain, computing each element's contribution at most once per discovery.
  _LocatorPathNode _pathNodeForElement(
    Element element,
    _DiscoverySession session,
  ) {
    final cached = session.pathNodes[element];
    if (cached != null) {
      return cached;
    }
    final pendingChain = <Element>[element];
    var base = _LocatorPathNode.root;
    for (final ancestor in _ancestorChainFor(element)) {
      final hit = session.pathNodes[ancestor];
      if (hit != null) {
        base = hit;
        break;
      }
      pendingChain.add(ancestor);
    }
    var node = base;
    for (final candidate in pendingChain.reversed) {
      if (!_shouldSkipPathElement(candidate, session)) {
        final segment = _locatorPathSegment(_typeNameFor(candidate, session));
        if (segment != null) {
          node = _LocatorPathNode(node, segment);
        }
      }
      session.pathNodes[candidate] = node;
    }
    return node;
  }

  String? _locatorPathSegment(String typeName) {
    if (typeName.startsWith('_')) {
      return null;
    }
    final slug = _slugify(typeName).replaceAll('-', '');
    return slug.isEmpty ? null : slug;
  }

  bool _shouldSkipPathElement(Element element, _DiscoverySession session) {
    final widget = element.widget;
    final typeName = _typeNameFor(element, session);
    if (typeName.startsWith('_')) {
      return true;
    }
    // Keep public layout scopes that describe a real branching layer. They
    // are especially valuable in key/semantics-free UIs where the same
    // control is repeated in a Stack, popup, or custom multi-child layout.
    // Retaining only these scopes keeps paths compact without throwing away
    // the information needed to distinguish layered branches.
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

  _ScrollableLocatorMetadata _scrollableMetadataForElement(
    Element element,
    _DiscoverySession session,
  ) {
    final scrollable = _nearestScrollableElement(element, session);
    if (scrollable == null) {
      return const _ScrollableLocatorMetadata();
    }
    return _ScrollableLocatorMetadata(
      path: _locatorPathForElement(scrollable, session),
      keyValue: _scrollableKeyValue(scrollable, session),
      typeName: _scrollableTypeName(scrollable, session),
    );
  }

  String _scrollableTypeName(Element element, _DiscoverySession session) {
    final ownType = _typeNameFor(element, session);
    if (ownType != 'Scrollable') {
      return ownType;
    }
    final pathHint = _scrollableTypeNameFromPath(
      _locatorPathForElement(element, session),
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

  Element? _nearestScrollableElement(
    Element element,
    _DiscoverySession session,
  ) {
    final memo = session.nearestScrollables;
    if (memo.containsKey(element)) {
      return memo[element];
    }
    Element? result;
    if (_marksViewportBoundary(element)) {
      result = element;
    } else {
      for (final ancestor in _ancestorChainFor(element)) {
        if (_marksViewportBoundary(ancestor)) {
          result = ancestor;
          break;
        }
      }
    }
    memo[element] = result;
    return result;
  }

  /// First non-empty key on [element] or its ancestors. Memoized per session:
  /// every target under the same scrollable asks the same scrollable element
  /// for its key, and keyless spines would otherwise re-walk the whole chain
  /// per target.
  String? _scrollableKeyValue(Element element, _DiscoverySession session) {
    final memo = session.scrollableKeyValues;
    if (memo.containsKey(element)) {
      return memo[element];
    }
    final ownKey = _keyValueForElement(element);
    String? result;
    if (ownKey != null && ownKey.isNotEmpty) {
      result = ownKey;
    } else {
      for (final ancestor in _ancestorChainFor(element)) {
        final ancestorKey = _keyValueForElement(ancestor);
        if (ancestorKey != null && ancestorKey.isNotEmpty) {
          result = ancestorKey;
          break;
        }
      }
    }
    memo[element] = result;
    return result;
  }

  List<String> _trimMeaningfulPathSegments(List<String> segments) {
    if (segments.isEmpty) {
      return segments;
    }
    final scaffoldIndex = segments.lastIndexOf('scaffold');
    if (scaffoldIndex >= 0) {
      return segments.sublist(scaffoldIndex);
    }
    final screenIndex = segments.lastIndexWhere(
      (segment) =>
          segment.endsWith('screen') ||
          segment.endsWith('page') ||
          segment.endsWith('dialog') ||
          segment.endsWith('drawer'),
    );
    if (screenIndex >= 0) {
      return segments.sublist(screenIndex);
    }
    if (segments.length > 8) {
      return segments.sublist(segments.length - 8);
    }
    return segments;
  }

  bool _isNoisyPathTypeName(String typeName) {
    return _pathNoiseTypeNames.contains(typeName) ||
        _pathNoiseTypePrefixes.any(typeName.startsWith);
  }

  bool _hasAnyMetadata(_TargetMetadata metadata) {
    return <String?>[
      metadata.text,
      metadata.keyValue,
      metadata.semanticId,
      metadata.tooltip,
    ].any((value) => value != null && value.isNotEmpty);
  }

  bool _isRenderable(Element element) {
    final renderObject = element.findRenderObject();
    if (renderObject is! RenderObject || !renderObject.attached) {
      return false;
    }
    if (renderObject is RenderBox) {
      if (!renderObject.hasSize) {
        return false;
      }
      final size = renderObject.size;
      return size.width > 0 && size.height > 0;
    }
    return true;
  }

  bool _overlapsClippedViewport(
    Element element,
    Rect? effectiveViewport,
    _DiscoverySession session,
  ) {
    if (effectiveViewport == null) {
      return true;
    }
    final bounds = _globalBoundsFor(element, session);
    if (bounds == null) {
      return false;
    }
    return bounds.overlaps(effectiveViewport);
  }

  bool _hasMeaningfulClippedViewportExposure(
    Element element,
    Rect? effectiveViewport, {
    required bool strictVisibility,
    required _DiscoverySession session,
  }) {
    if (effectiveViewport == null) {
      return true;
    }
    final bounds = _globalBoundsFor(element, session);
    if (bounds == null) {
      return false;
    }
    return _rectHasMeaningfulExposure(
      bounds,
      effectiveViewport,
      strictVisibility: strictVisibility,
    );
  }

  bool _marksViewportBoundary(Element element) {
    return (element is StatefulElement && element.state is ScrollableState) ||
        policy.marksScrollableBoundary(element);
  }

  Map<Element, CockpitTarget> _explicitTargetsByElement(
    List<CockpitTarget> explicitTargets,
  ) {
    final targetsByElement = Map<Element, CockpitTarget>.identity();
    for (final target in explicitTargets) {
      final element = target.diagnosticNodeProvider?.call();
      if (element is Element) {
        targetsByElement[element] = target;
      }
    }
    return targetsByElement;
  }

  bool _shouldDeferSemanticsOnlyCandidate(
    Element element,
    CockpitSemanticsTargetInfo? semantics,
    _DiscoverySession session,
  ) {
    final widget = element.widget;
    final typeName = _typeNameFor(element, session);
    if (typeName.startsWith('_')) {
      return true;
    }
    if (widget is Semantics && _keyValueForElement(element) == null) {
      return true;
    }
    if (widget is Dismissible ||
        widget is Listener && !_widgetHandlesHover(widget) ||
        widget is MouseRegion && !_widgetHandlesHover(widget) ||
        widget is IgnorePointer ||
        widget is ExcludeSemantics ||
        widget is MergeSemantics ||
        widget is InheritedWidget ||
        widget is ParentDataWidget<ParentData> ||
        widget is Focus) {
      return true;
    }
    if (policy.matchesInteractiveWidget(element)) {
      return false;
    }
    if (_ownsSupportedSemanticsActions(widget, semantics)) {
      return false;
    }
    // RadioGroup-managed radios expose activation only through semantics, so
    // keep the public widget addressable instead of deferring to internals.
    if (widget is Radio || widget is RadioListTile) {
      return false;
    }

    final localKey = _keyValueForElement(element);
    final localSemanticId = _semanticIdForElement(element, session);
    final localTooltip = _tooltipForElement(element, session);
    final localText = _passiveTextForElement(element);
    if ((widget is StatelessWidget || widget is StatefulWidget) &&
        localKey != null &&
        localSemanticId == null &&
        localTooltip == null &&
        localText == null) {
      return true;
    }

    final selfSignals = <String?>[
      localKey,
      localSemanticId,
      localTooltip,
      localText,
    ].where((value) => value != null && value.isNotEmpty);

    return selfSignals.isEmpty;
  }

  bool _ownsSupportedSemanticsActions(
    Widget widget,
    CockpitSemanticsTargetInfo? semantics,
  ) {
    if (semantics == null) {
      return false;
    }
    if (widget is Slider ||
        widget is RangeSlider ||
        widget is CupertinoSlider) {
      return semantics.supports(SemanticsAction.increase) ||
          semantics.supports(SemanticsAction.decrease);
    }
    if (widget is PopupMenuButton<Object?> ||
        widget is DropdownButton<Object?> ||
        widget is DropdownButtonFormField<Object?>) {
      return semantics.supports(SemanticsAction.tap);
    }
    return false;
  }

  bool _shouldDeferPassiveCandidate(
    Element element,
    CockpitSemanticsTargetInfo? semantics,
    _DiscoverySession session,
  ) {
    final widget = element.widget;
    final typeName = _typeNameFor(element, session);
    if (typeName.startsWith('_') || _isFrameworkMirroredKeyedSubtree(widget)) {
      return true;
    }
    if (widget is InheritedWidget ||
        widget is ParentDataWidget<ParentData> ||
        widget is Focus ||
        widget is Listener && !_widgetHandlesHover(widget) ||
        widget is IgnorePointer ||
        widget is MouseRegion && !_widgetHandlesHover(widget) ||
        widget is ExcludeSemantics ||
        widget is MergeSemantics) {
      return true;
    }

    final localSignals = <String?>[
      _keyValueForElement(element),
      _semanticIdForElement(element, session),
      _tooltipForElement(element, session),
      _passiveTextForElement(element),
    ].where((value) => value != null && value.isNotEmpty);
    if (localSignals.isNotEmpty) {
      return false;
    }

    return semantics != null;
  }

  bool _isFrameworkMirroredKeyedSubtree(Widget widget) {
    if (widget is! KeyedSubtree) {
      return false;
    }
    final key = widget.key;
    return key is ValueKey<Object?> && key.value is Key;
  }

  CockpitTapHandler? _tapHandlerForElement(
    Element element,
    _DiscoverySession session,
  ) {
    final customHandler = policy.tapHandlerForElement?.call(element);
    if (customHandler != null) {
      return customHandler;
    }
    final cupertinoSegmentHandler = _cupertinoSegmentTapHandlerForElement(
      element,
      session,
    );
    if (cupertinoSegmentHandler != null) {
      return cupertinoSegmentHandler;
    }
    final widget = element.widget;
    if (widget is ButtonStyleButton) {
      return widget.onPressed;
    }
    if (widget is IconButton) {
      return widget.onPressed;
    }
    if (widget is FloatingActionButton) {
      return widget.onPressed;
    }
    if (widget is InkResponse) {
      return widget.onTap;
    }
    if (widget is GestureDetector) {
      return widget.onTap;
    }
    if (widget is ListTile) {
      return widget.onTap;
    }
    if (widget is ActionChip) {
      return widget.onPressed;
    }
    if (widget is CupertinoButton) {
      return widget.onPressed;
    }
    if (widget is CupertinoListTile) {
      return widget.onTap;
    }
    if (widget is ChoiceChip && widget.onSelected != null) {
      return () => widget.onSelected!.call(!widget.selected);
    }
    if (widget is FilterChip && widget.onSelected != null) {
      return () => widget.onSelected!.call(!widget.selected);
    }
    if (widget is InputChip) {
      if (widget.onPressed != null) {
        return widget.onPressed;
      }
      if (widget.onSelected != null) {
        return () => widget.onSelected!.call(!widget.selected);
      }
    }
    if (widget is Checkbox && widget.onChanged != null) {
      return () => widget.onChanged!.call(
        _nextCheckboxValue(widget.value, tristate: widget.tristate),
      );
    }
    if (widget is CheckboxListTile && widget.onChanged != null) {
      return () => widget.onChanged!.call(
        _nextCheckboxValue(widget.value, tristate: widget.tristate),
      );
    }
    if (widget is Switch && widget.onChanged != null) {
      return () => widget.onChanged!.call(!widget.value);
    }
    if (widget is SwitchListTile && widget.onChanged != null) {
      return () => widget.onChanged!.call(!widget.value);
    }
    if (widget is CupertinoCheckbox && widget.onChanged != null) {
      return () => widget.onChanged!.call(
        _nextCheckboxValue(widget.value, tristate: widget.tristate),
      );
    }
    if (widget is CupertinoSwitch && widget.onChanged != null) {
      return () => widget.onChanged!.call(!widget.value);
    }
    if (widget is Radio) {
      // Reading the generic ValueChanged<T?> through Radio<dynamic> trips
      // Dart's covariant-generics soundness check, so go through dynamic.
      return _radioTapHandler(
        onChanged: (widget as dynamic).onChanged as Function?,
        value: widget.value,
        groupValue: widget.groupValue,
        toggleable: widget.toggleable,
      );
    }
    if (widget is RadioListTile) {
      return _radioTapHandler(
        onChanged: (widget as dynamic).onChanged as Function?,
        value: widget.value,
        groupValue: widget.groupValue,
        toggleable: widget.toggleable,
      );
    }
    if (widget is CupertinoRadio) {
      return _radioTapHandler(
        onChanged: (widget as dynamic).onChanged as Function?,
        value: widget.value,
        groupValue: widget.groupValue,
        toggleable: widget.toggleable,
      );
    }
    if (widget is CupertinoButton) {
      return widget.enabled ? widget.onPressed : null;
    }
    if (widget is CupertinoListTile) {
      return widget.onTap;
    }
    final editableState = _editableTextStateForElement(element);
    if (editableState != null) {
      final state = editableState;
      return () => state.widget.focusNode.requestFocus();
    }
    return null;
  }

  bool _hoverableForElement(
    Element element, {
    bool includeAncestors = false,
    required _DiscoverySession session,
  }) {
    if (_widgetHandlesHover(element.widget)) {
      return true;
    }
    if (!includeAncestors) {
      return false;
    }
    for (final ancestor in _ancestorChainFor(element)) {
      if (_widgetHandlesHover(ancestor.widget)) {
        return true;
      }
    }
    return false;
  }

  bool _widgetHandlesHover(Widget widget) {
    if (widget is MouseRegion) {
      return widget.onEnter != null ||
          widget.onHover != null ||
          widget.onExit != null;
    }
    if (widget is Listener) {
      return widget.onPointerHover != null;
    }
    return false;
  }

  /// Infers pointer capabilities from public Flutter widget contracts.
  ///
  /// Custom controls commonly use a GestureDetector/RawGestureDetector or a
  /// Listener without Semantics or a Key. Publishing the recognizer-backed
  /// commands keeps those controls locatable and lets the executor deliver
  /// real pointer events instead of forcing coordinate guesses.
  Set<CockpitCommandType> _gestureCommandsForElement(
    Element element,
    _DiscoverySession session, {
    required bool includeInferredInteraction,
  }) {
    final widget = element.widget;
    final commands = <CockpitCommandType>{};

    // Scrollable handles PointerScrollEvent through its internal listener;
    // expose wheel as a real input path in addition to drag-based scrolling.
    if (includeInferredInteraction && widget is Scrollable) {
      commands.add(CockpitCommandType.wheel);
    }

    if (widget is GestureDetector) {
      final hasTap =
          widget.onTapDown != null ||
          widget.onTapUp != null ||
          (includeInferredInteraction &&
              (widget.onTap != null ||
                  widget.onTapMove != null ||
                  widget.onTapCancel != null));
      if (hasTap) commands.add(CockpitCommandType.tap);

      final hasDoubleTap =
          widget.onDoubleTapDown != null ||
          (includeInferredInteraction &&
              (widget.onDoubleTap != null || widget.onDoubleTapCancel != null));
      if (hasDoubleTap) commands.add(CockpitCommandType.doubleTap);

      final hasLongPress =
          widget.onLongPressDown != null ||
          widget.onLongPressStart != null ||
          widget.onLongPressEnd != null ||
          (includeInferredInteraction &&
              (widget.onLongPress != null ||
                  widget.onLongPressMoveUpdate != null ||
                  widget.onLongPressUp != null ||
                  widget.onLongPressCancel != null ||
                  widget.onSecondaryLongPress != null ||
                  widget.onTertiaryLongPress != null));
      if (hasLongPress) commands.add(CockpitCommandType.longPress);

      final hasDrag =
          widget.onPanStart != null ||
          widget.onPanUpdate != null ||
          widget.onPanEnd != null ||
          widget.onHorizontalDragStart != null ||
          widget.onHorizontalDragUpdate != null ||
          widget.onHorizontalDragEnd != null ||
          widget.onVerticalDragStart != null ||
          widget.onVerticalDragUpdate != null ||
          widget.onVerticalDragEnd != null ||
          (includeInferredInteraction &&
              (widget.onPanCancel != null ||
                  widget.onHorizontalDragCancel != null ||
                  widget.onVerticalDragCancel != null));
      if (hasDrag) {
        commands.addAll(const <CockpitCommandType>{
          CockpitCommandType.drag,
          CockpitCommandType.fling,
          CockpitCommandType.swipe,
        });
      }

      if (includeInferredInteraction) {
        final hasScale =
            widget.onScaleStart != null ||
            widget.onScaleUpdate != null ||
            widget.onScaleEnd != null;
        if (hasScale) {
          commands.addAll(const <CockpitCommandType>{
            CockpitCommandType.pinchZoom,
            CockpitCommandType.rotate,
            CockpitCommandType.panZoom,
            CockpitCommandType.multiTouch,
          });
        }
      }
    } else if (widget is RawGestureDetector) {
      // Scrollable and standard gesture wrappers build private/internal
      // RawGestureDetector nodes that are not user controls.
      if (_isFrameworkPlumbingRawGestureDetector(element, session)) {
        return commands;
      }
      for (final type in widget.gestures.keys) {
        final name = type.toString().toLowerCase();
        if (name.contains('tap')) commands.add(CockpitCommandType.tap);
        if (name.contains('doubletap')) {
          commands.add(CockpitCommandType.doubleTap);
        }
        if (name.contains('longpress')) {
          commands.add(CockpitCommandType.longPress);
        }
        if (name.contains('drag') || name.contains('pan')) {
          commands.addAll(const <CockpitCommandType>{
            CockpitCommandType.drag,
            CockpitCommandType.fling,
            CockpitCommandType.swipe,
          });
        }
        if (name.contains('scale')) {
          commands.addAll(const <CockpitCommandType>{
            CockpitCommandType.pinchZoom,
            CockpitCommandType.rotate,
            CockpitCommandType.panZoom,
            CockpitCommandType.multiTouch,
          });
        }
      }
    } else if (widget is Listener) {
      if (widget.onPointerDown != null &&
          widget.onPointerUp != null &&
          !_isFrameworkPlumbingListener(element, session) &&
          _hasListenerAddressableSignal(element, session)) {
        commands.add(CockpitCommandType.tap);
        if (widget.onPointerMove != null) {
          commands.addAll(const <CockpitCommandType>{
            CockpitCommandType.drag,
            CockpitCommandType.swipe,
          });
        }
      }
      if (includeInferredInteraction) {
        if (widget.onPointerSignal != null) {
          commands.add(CockpitCommandType.wheel);
        }
        if (widget.onPointerMove != null || widget.onPointerCancel != null) {
          commands.addAll(const <CockpitCommandType>{
            CockpitCommandType.drag,
            CockpitCommandType.fling,
            CockpitCommandType.swipe,
          });
        }
      }
    } else if (!includeInferredInteraction) {
      return commands;
    } else if (widget is Dismissible) {
      commands.addAll(const <CockpitCommandType>{
        CockpitCommandType.drag,
        CockpitCommandType.fling,
        CockpitCommandType.swipe,
      });
    } else if (widget is LongPressDraggable) {
      commands.addAll(const <CockpitCommandType>{
        CockpitCommandType.longPress,
        CockpitCommandType.drag,
        CockpitCommandType.fling,
        CockpitCommandType.swipe,
      });
    } else if (widget is Draggable) {
      commands.addAll(const <CockpitCommandType>{
        CockpitCommandType.drag,
        CockpitCommandType.fling,
        CockpitCommandType.swipe,
      });
    } else if (widget is InteractiveViewer) {
      if (widget.panEnabled) {
        commands.addAll(const <CockpitCommandType>{
          CockpitCommandType.drag,
          CockpitCommandType.fling,
          CockpitCommandType.swipe,
          CockpitCommandType.panZoom,
        });
      }
      if (widget.scaleEnabled) {
        commands.addAll(const <CockpitCommandType>{
          CockpitCommandType.pinchZoom,
          CockpitCommandType.rotate,
          CockpitCommandType.multiTouch,
        });
      }
      if (widget.trackpadScrollCausesScale) {
        commands.add(CockpitCommandType.wheel);
      }
    }

    return commands;
  }

  CockpitTapHandler? _cupertinoSegmentTapHandlerForElement(
    Element element,
    _DiscoverySession session,
  ) {
    final control = _cupertinoSegmentControlAncestor(element, session);
    if (control == null) {
      return null;
    }
    final controlWidget = control.widget;
    final children = switch (controlWidget) {
      CupertinoSegmentedControl(:final children) => children,
      CupertinoSlidingSegmentedControl(:final children) => children,
      _ => const <Object, Widget>{},
    };
    final matches = children.entries
        .where((entry) => _elementContainsWidget(element, entry.value))
        .toList(growable: false);
    if (matches.length != 1) {
      return null;
    }
    final value = matches.single.key;
    if (controlWidget is CupertinoSegmentedControl) {
      if (controlWidget.disabledChildren.contains(value)) {
        return null;
      }
      final callback = (controlWidget as dynamic).onValueChanged as Function;
      return () {
        if (controlWidget.groupValue != value) {
          Function.apply(callback, <Object?>[value]);
        }
      };
    }
    if (controlWidget is CupertinoSlidingSegmentedControl) {
      if (controlWidget.disabledChildren.contains(value)) {
        return null;
      }
      final callback = (controlWidget as dynamic).onValueChanged as Function;
      return () {
        if (controlWidget.groupValue != value) {
          Function.apply(callback, <Object?>[value]);
        }
      };
    }
    return null;
  }

  bool _elementContainsWidget(Element element, Widget widget) {
    if (identical(element.widget, widget)) {
      return true;
    }
    var found = false;
    void visit(Element child) {
      if (found || !child.mounted) {
        return;
      }
      if (identical(child.widget, widget)) {
        found = true;
        return;
      }
      child.visitChildElements(visit);
    }

    element.visitChildElements(visit);
    return found;
  }

  bool? _nextCheckboxValue(bool? value, {required bool tristate}) {
    if (!tristate) {
      return !(value ?? false);
    }
    return switch (value) {
      false => true,
      true => null,
      null => false,
    };
  }

  CockpitTapHandler? _radioTapHandler({
    required Function? onChanged,
    required Object? value,
    required Object? groupValue,
    required bool toggleable,
  }) {
    if (onChanged == null) {
      return null;
    }
    return () {
      if (groupValue == value) {
        if (toggleable) {
          onChanged(null);
        }
        return;
      }
      onChanged(value);
    };
  }

  CockpitEnterTextHandler? _enterTextHandlerForElement(Element element) {
    final customHandler = policy.enterTextHandlerForElement?.call(element);
    if (customHandler != null) {
      return customHandler;
    }
    final textInputHandler = _textInputHandlerForElement(element);
    if (textInputHandler == null) {
      return null;
    }
    return (text) => textInputHandler(
      CockpitTextInputRequest(text: text, clearExisting: true),
    );
  }

  CockpitTextInputHandler? _textInputHandlerForElement(Element element) {
    final customHandler = policy.textInputHandlerForElement?.call(element);
    if (customHandler != null) {
      return customHandler;
    }
    final editableState = _editableTextStateForElement(element);
    if (editableState == null) {
      return null;
    }

    final state = editableState;
    return (request) {
      if (!state.mounted) {
        return;
      }
      if (request.requestFocus) {
        state.widget.focusNode.requestFocus();
      }
      if (request.hasEditingMutation) {
        final currentValue = state.widget.controller.value;
        final requestedText = request.text;
        String resolvedText;
        int defaultCursorOffset;
        if (requestedText == null) {
          resolvedText = request.clearExisting ? '' : currentValue.text;
          defaultCursorOffset = resolvedText.length;
        } else if (request.clearExisting) {
          resolvedText = requestedText;
          defaultCursorOffset = requestedText.length;
        } else if (currentValue.selection.isValid) {
          final start = currentValue.selection.start.clamp(
            0,
            currentValue.text.length,
          );
          final end = currentValue.selection.end.clamp(
            0,
            currentValue.text.length,
          );
          resolvedText = currentValue.text.replaceRange(
            start,
            end,
            requestedText,
          );
          defaultCursorOffset = start + requestedText.length;
        } else {
          resolvedText = currentValue.text + requestedText;
          defaultCursorOffset = resolvedText.length;
        }
        final selectionBase = request.selectionBase;
        final selectionExtent = request.selectionExtent ?? selectionBase;
        final selection = selectionBase == null
            ? (requestedText != null || request.clearExisting
                  ? TextSelection.collapsed(offset: defaultCursorOffset)
                  : currentValue.selection)
            : TextSelection(
                baseOffset: selectionBase.clamp(0, resolvedText.length),
                extentOffset: (selectionExtent ?? selectionBase).clamp(
                  0,
                  resolvedText.length,
                ),
              );
        final composingBase = request.composingBase;
        final composingExtent = request.composingExtent ?? composingBase;
        final composing = composingBase == null
            ? (requestedText != null || request.clearExisting
                  ? TextRange.empty
                  : currentValue.composing)
            : TextRange(
                start: composingBase.clamp(0, resolvedText.length),
                end: (composingExtent ?? composingBase).clamp(
                  0,
                  resolvedText.length,
                ),
              );
        final value = currentValue.copyWith(
          text: resolvedText,
          selection: selection,
          composing: composing,
        );
        state.userUpdateTextEditingValue(value, SelectionChangedCause.keyboard);
      }
      final action = request.inputAction;
      if (action != null && state.mounted) {
        state.performAction(_mapTextInputAction(action));
      }
    };
  }

  TextInputAction _mapTextInputAction(CockpitTextInputAction action) {
    return switch (action) {
      CockpitTextInputAction.done => TextInputAction.done,
      CockpitTextInputAction.next => TextInputAction.next,
      CockpitTextInputAction.previous => TextInputAction.previous,
      CockpitTextInputAction.search => TextInputAction.search,
      CockpitTextInputAction.send => TextInputAction.send,
      CockpitTextInputAction.go => TextInputAction.go,
      CockpitTextInputAction.newline => TextInputAction.newline,
      CockpitTextInputAction.none => TextInputAction.none,
      CockpitTextInputAction.unspecified => TextInputAction.unspecified,
      CockpitTextInputAction.continueAction => TextInputAction.continueAction,
      CockpitTextInputAction.emergencyCall => TextInputAction.emergencyCall,
      CockpitTextInputAction.join => TextInputAction.join,
      CockpitTextInputAction.route => TextInputAction.route,
    };
  }

  CockpitLongPressHandler? _longPressHandlerForElement(Element element) {
    final customHandler = policy.longPressHandlerForElement?.call(element);
    if (customHandler != null) {
      return customHandler;
    }
    final widget = element.widget;
    if (widget is InkResponse) {
      return widget.onLongPress;
    }
    if (widget is GestureDetector) {
      return widget.onLongPress;
    }
    if (widget is ListTile) {
      return widget.onLongPress;
    }
    if (widget is CupertinoButton) {
      return widget.onLongPress;
    }
    return null;
  }

  CockpitDoubleTapHandler? _doubleTapHandlerForElement(Element element) {
    final customHandler = policy.doubleTapHandlerForElement?.call(element);
    if (customHandler != null) {
      return customHandler;
    }
    final widget = element.widget;
    if (widget is InkResponse) {
      return widget.onDoubleTap;
    }
    if (widget is GestureDetector) {
      return widget.onDoubleTap;
    }
    return null;
  }

  EditableTextState? _editableTextStateForElement(Element element) {
    if (element is StatefulElement && element.state is EditableTextState) {
      return element.state as EditableTextState;
    }

    final widget = element.widget;
    if (widget is! TextField &&
        widget is! TextFormField &&
        widget is! CupertinoTextField &&
        widget is! CupertinoSearchTextField &&
        widget is! EditableText) {
      return null;
    }

    EditableTextState? editableState;

    void visit(Element candidate) {
      if (editableState != null || !candidate.mounted) {
        return;
      }
      if (candidate is StatefulElement &&
          candidate.state is EditableTextState) {
        editableState = candidate.state as EditableTextState;
        return;
      }
      candidate.visitChildElements(visit);
    }

    element.visitChildElements(visit);
    return editableState;
  }

  bool _isObscuredTextInput(Element element) =>
      _editableTextStateForElement(element)?.widget.obscureText == true;

  bool _isRouteScopeSemanticsWidget(Semantics widget) =>
      widget.properties.scopesRoute == true ||
      widget.properties.namesRoute == true;

  bool _isFrameworkPlumbingListener(
    Element element,
    _DiscoverySession session,
  ) {
    var depth = 0;
    for (final ancestor in _ancestorChainFor(element)) {
      if (depth >= 6) break;
      final widget = ancestor.widget;
      if (widget is RawGestureDetector ||
          widget is GestureDetector ||
          widget is Scrollable ||
          widget is EditableText ||
          widget is TextField ||
          widget is TextFormField ||
          widget is TapRegion ||
          widget is SelectableRegion ||
          widget is ModalBarrier ||
          widget is ReorderableList ||
          widget is ButtonStyleButton ||
          widget is InkResponse ||
          widget is InkWell ||
          widget is Tooltip) {
        return true;
      }
      final typeName = _typeNameFor(ancestor, session);
      if (typeName == 'MaterialApp' ||
          typeName == 'WidgetsApp' ||
          typeName == 'Overlay' ||
          typeName == 'Navigator' ||
          typeName == 'Focus' ||
          typeName == 'RawTooltip') {
        return true;
      }
      if (widget is RenderObjectWidget &&
          !_isTransparentPlumbingWrapper(widget, typeName)) {
        break;
      }
      depth += 1;
    }
    return false;
  }

  bool _isFrameworkPlumbingRawGestureDetector(
    Element element,
    _DiscoverySession session,
  ) {
    var depth = 0;
    for (final ancestor in _ancestorChainFor(element)) {
      if (depth >= 6) break;
      final widget = ancestor.widget;
      if (widget is Scrollable ||
          widget is GestureDetector ||
          widget is EditableText ||
          widget is TextField ||
          widget is TextFormField ||
          widget is TapRegion ||
          widget is SelectableRegion ||
          widget is ModalBarrier ||
          widget is ReorderableList ||
          widget is ButtonStyleButton ||
          widget is InkResponse ||
          widget is InkWell ||
          widget is Slider ||
          widget is Tooltip) {
        return true;
      }
      final typeName = _typeNameFor(ancestor, session);
      if (typeName == '_ScrollableScope' ||
          typeName == '_ScrollSemantics' ||
          typeName == 'TextSelectionGestureDetector' ||
          typeName == 'MaterialApp' ||
          typeName == 'WidgetsApp' ||
          typeName == 'Overlay' ||
          typeName == 'Navigator' ||
          typeName == 'Scrollbar' ||
          typeName == 'RawTooltip') {
        return true;
      }
      // Scrollable wraps its internal RawGestureDetector directly in a
      // wheel-only Listener inside _ScrollableScope.
      if (widget is Listener &&
          depth == 0 &&
          widget.onPointerSignal != null &&
          widget.onPointerDown == null &&
          widget.onPointerUp == null) {
        depth += 1;
        continue;
      }
      if (widget is RenderObjectWidget &&
          !_isTransparentPlumbingWrapper(widget, typeName)) {
        break;
      }
      depth += 1;
    }
    return false;
  }

  bool _isTransparentPlumbingWrapper(Widget widget, String typeName) =>
      widget is Semantics ||
      widget is ExcludeSemantics ||
      widget is MergeSemantics ||
      widget is BlockSemantics ||
      widget is MetaData ||
      widget is IgnorePointer ||
      widget is AbsorbPointer ||
      widget is MouseRegion ||
      widget is NotificationListener ||
      widget is RepaintBoundary ||
      typeName.startsWith('_');

  bool _hasListenerAddressableSignal(
    Element element,
    _DiscoverySession session,
  ) {
    if (_hasMultipleInteractiveDescendants(element)) {
      return false;
    }
    if (_keyValueForElement(element) != null ||
        _semanticIdForElement(element, session) != null ||
        _tooltipForElement(element, session) != null) {
      return true;
    }
    final resolved = cockpitResolveSemanticsTargetInfo(element);
    if (resolved != null &&
        resolved.tightlyWraps(
          element,
          elementBounds: _globalBoundsFor(element, session),
        ) &&
        (resolved.label != null ||
            resolved.identifier != null ||
            resolved.tooltip != null ||
            resolved.inferredRole != null)) {
      return true;
    }
    for (final ancestor in _ancestorChainFor(element)) {
      final widget = ancestor.widget;
      if (widget is CockpitTargetMeta) {
        return widget.id != null ||
            widget.label != null ||
            widget.role != null ||
            widget.hint != null;
      }
      if (widget is RenderObjectWidget &&
          widget is! Semantics &&
          !_typeNameFor(ancestor, session).startsWith('_')) {
        break;
      }
    }
    return _hasConciseListenerSubtreeText(element);
  }

  bool _hasMultipleInteractiveDescendants(Element root) {
    var count = 0;
    void visit(Element node) {
      if (count >= 2 || !node.mounted) return;
      final widget = node.widget;
      final isInteractive =
          widget is ButtonStyleButton ||
          widget is IconButton ||
          widget is FloatingActionButton ||
          widget is CupertinoButton ||
          widget is ListTile ||
          widget is CheckboxListTile ||
          widget is SwitchListTile ||
          widget is RadioListTile ||
          widget is Checkbox ||
          widget is Switch ||
          widget is Radio ||
          widget is Slider ||
          widget is RangeSlider ||
          widget is CupertinoSlider ||
          widget is CupertinoSwitch ||
          widget is CupertinoCheckbox ||
          widget is CupertinoRadio ||
          widget is TextField ||
          widget is TextFormField ||
          widget is CupertinoTextField ||
          widget is CupertinoSearchTextField ||
          widget is EditableText ||
          widget is PopupMenuButton ||
          widget is DropdownButton ||
          widget is ChoiceChip ||
          widget is FilterChip ||
          widget is ActionChip ||
          widget is InputChip ||
          (widget is GestureDetector &&
              (widget.onTap != null ||
                  widget.onTapUp != null ||
                  widget.onTapDown != null ||
                  widget.onLongPress != null ||
                  widget.onDoubleTap != null)) ||
          (widget is RawGestureDetector && widget.gestures.isNotEmpty) ||
          (widget is InkResponse &&
              (widget.onTap != null ||
                  widget.onLongPress != null ||
                  widget.onDoubleTap != null)) ||
          (widget is Listener &&
              widget.onPointerDown != null &&
              widget.onPointerUp != null);
      if (isInteractive) {
        count += 1;
        return;
      }
      node.visitChildElements(visit);
    }

    root.visitChildElements(visit);
    return count >= 2;
  }

  bool _hasConciseListenerSubtreeText(Element root) {
    var textWidgetCount = 0;
    var hasText = false;
    void visit(Element node) {
      if (textWidgetCount > 3 || !node.mounted) return;
      final widget = node.widget;
      if (widget is Text || widget is RichText) {
        final text = _textFromWidget(widget);
        if (text != null && text.isNotEmpty) {
          hasText = true;
          textWidgetCount += 1;
        }
        return;
      }
      node.visitChildElements(visit);
    }

    root.visitChildElements(visit);
    return hasText && textWidgetCount <= 3;
  }

  bool _wrapsTabItem(Element element) {
    if (element.widget is! InkWell &&
        element.widget is! InkResponse &&
        element.widget is! GestureDetector) {
      return false;
    }
    var insideTabBar = false;
    for (final ancestor in _ancestorChainFor(element)) {
      final widget = ancestor.widget;
      if (widget is TabBar) {
        insideTabBar = true;
        break;
      }
      if (widget is TabBarView ||
          widget is Scaffold ||
          widget is Navigator ||
          widget is Overlay) {
        break;
      }
    }
    if (!insideTabBar) {
      return false;
    }
    var found = false;
    var visited = 0;
    void visit(Element node) {
      if (found || visited >= 128 || !node.mounted) return;
      visited += 1;
      final widget = node.widget;
      if (widget is Tab) {
        found = true;
        return;
      }
      if (widget is TabBar ||
          widget is TabBarView ||
          widget is Scaffold ||
          widget is Navigator ||
          widget is Overlay) {
        return;
      }
      node.visitChildElements(visit);
    }

    element.visitChildElements(visit);
    return found;
  }

  ({String? keyValue, String? semanticId, String? role})?
  _promoteCustomWidgetOwner(
    Element element,
    _DiscoverySession session, {
    required Set<CockpitCommandType> supportedCommands,
    required CockpitControlState? control,
  }) {
    final widget = element.widget;
    final isGenericInteractive =
        widget is GestureDetector ||
        widget is InkWell ||
        widget is InkResponse ||
        widget is Listener ||
        widget is RawGestureDetector;
    if (!isGenericInteractive) {
      return null;
    }
    final elementBounds = _globalBoundsFor(element, session);
    if (elementBounds == null || elementBounds.isEmpty) {
      return null;
    }
    String? keyValue;
    String? semanticId;
    String? role;
    var depth = 0;
    for (final ancestor in _ancestorChainFor(element)) {
      if (depth >= 6) break;
      final ancestorWidget = ancestor.widget;
      if (ancestorWidget is Scaffold ||
          ancestorWidget is Dialog ||
          ancestorWidget is AlertDialog ||
          ancestorWidget is SimpleDialog ||
          ancestorWidget is CupertinoAlertDialog ||
          ancestorWidget is Scrollable ||
          ancestorWidget is Overlay ||
          ancestorWidget is Navigator ||
          ancestorWidget is ModalBarrier) {
        break;
      }
      final ancestorBounds = _globalBoundsFor(ancestor, session);
      if (ancestorBounds == null ||
          _rectAffinity(ancestorBounds, elementBounds) < 0.85) {
        break;
      }
      final typeName = _typeNameFor(ancestor, session);
      if ((ancestorWidget is StatelessWidget ||
              ancestorWidget is StatefulWidget) &&
          !typeName.startsWith('_') &&
          !_frameworkWrapperTypeNames.contains(typeName)) {
        keyValue ??= _keyValueForElement(ancestor);
        semanticId ??= _semanticIdFromWidget(ancestorWidget);
        role ??= cockpitInferTargetRole(
          typeName: typeName,
          supportedCommands: supportedCommands,
          control: control,
        );
        if (keyValue != null && role != null) {
          break;
        }
      }
      depth += 1;
    }
    if (keyValue == null && semanticId == null && role == null) {
      return null;
    }
    return (keyValue: keyValue, semanticId: semanticId, role: role);
  }

  double _rectAffinity(Rect outer, Rect inner) {
    final intersection = outer.intersect(inner);
    if (intersection.width <= 0 || intersection.height <= 0) {
      return 0;
    }
    final intersectionArea = intersection.width * intersection.height;
    final largerArea = math.max(
      outer.width * outer.height,
      inner.width * inner.height,
    );
    return largerArea <= 0 ? 0 : intersectionArea / largerArea;
  }

  String? _externalSiblingInputLabel(Element element) {
    var previous = element;
    var flexDepth = 0;
    for (final ancestor in _ancestorChainFor(element)) {
      final widget = ancestor.widget;
      if (widget is Scrollable ||
          widget is Scaffold ||
          widget is Dialog ||
          widget is AlertDialog ||
          widget is SimpleDialog ||
          widget is CupertinoAlertDialog ||
          widget is Card ||
          widget is ExpansionTile ||
          widget is BottomSheet ||
          widget is TabBarView ||
          widget is PageView ||
          widget is CockpitTargetMeta ||
          widget is FormField) {
        break;
      }
      if (widget is Flex) {
        flexDepth += 1;
        if (flexDepth > 4 || _hasMultipleEditableTexts(ancestor)) {
          break;
        }
        final children = <Element>[];
        ancestor.visitChildElements(children.add);
        final index = children.indexOf(previous);
        if (index > 0) {
          var labelIndex = index - 1;
          if (labelIndex > 0 && _isPureSpacerSizedBox(children[labelIndex])) {
            labelIndex -= 1;
          }
          final label = _extractConciseLabelText(children[labelIndex]);
          if (label != null) {
            return label;
          }
        }
      }
      previous = ancestor;
    }
    return null;
  }

  bool _isPureSpacerSizedBox(Element element) {
    final widget = element.widget;
    return widget is SizedBox && widget.child == null;
  }

  bool _hasMultipleEditableTexts(Element root) {
    var count = 0;
    void visit(Element node) {
      if (count >= 2 || !node.mounted) return;
      if (node.widget is EditableText) {
        count += 1;
        return;
      }
      node.visitChildElements(visit);
    }

    root.visitChildElements(visit);
    return count >= 2;
  }

  String? _extractConciseLabelText(Element root) {
    String? found;
    var textCount = 0;
    var aborted = false;
    void visit(Element node) {
      if (aborted || !node.mounted) return;
      final widget = node.widget;
      if (widget is EditableText ||
          widget is ButtonStyleButton ||
          widget is IconButton ||
          widget is CupertinoButton ||
          widget is ListTile ||
          widget is ChoiceChip ||
          widget is FilterChip ||
          widget is ActionChip ||
          widget is CheckboxListTile ||
          widget is SwitchListTile ||
          widget is GestureDetector ||
          widget is RawGestureDetector ||
          widget is Listener ||
          widget is InkResponse ||
          widget is PopupMenuButton ||
          widget is DropdownButton) {
        aborted = true;
        return;
      }
      if (widget is Text) {
        textCount += 1;
        if (textCount > 1) {
          aborted = true;
          return;
        }
        found = _normalizeText(widget.data ?? widget.textSpan?.toPlainText());
        return;
      }
      if (widget is RichText) {
        textCount += 1;
        if (textCount > 1) {
          aborted = true;
          return;
        }
        found = _normalizeText(widget.text.toPlainText());
        return;
      }
      node.visitChildElements(visit);
    }

    visit(root);
    if (aborted || found == null) return null;
    final trimmed = found!;
    if (trimmed.isEmpty || trimmed.length > 48) return null;
    if (_counterOrDigitsPattern.hasMatch(trimmed)) return null;
    return trimmed;
  }

  _TargetMetadata _extractInteractiveMetadata(
    Element element, {
    required CockpitSemanticsTargetInfo? semantics,
    required bool isTextInput,
    required _DiscoverySession session,
  }) {
    final obscured = isTextInput && _isObscuredTextInput(element);
    final inputLabel = _inputLabelForElement(element, session);
    final externalInputLabel = isTextInput && inputLabel == null
        ? _externalSiblingInputLabel(element)
        : null;
    final inputError = _inputErrorForElement(element, session);
    final directText = obscured
        ? null
        : _interactiveTextForElement(element, session);
    final text = isTextInput && inputLabel != null
        ? _joinTextSignals(<String?>[inputLabel, inputError])
        : isTextInput && directText == null && externalInputLabel != null
        ? _joinTextSignals(<String?>[externalInputLabel, inputError])
        : _firstNonEmpty(<String?>[
            policy.extractText?.call(element),
            directText,
            semantics?.label,
            if (!obscured) semantics?.value,
            semantics?.hint,
            _passiveTextForElement(element),
            inputLabel,
            externalInputLabel,
          ]);
    return _TargetMetadata(
      text: text,
      keyValue: _keyValueForElement(element),
      semanticId: _firstNonEmpty(<String?>[
        semantics?.identifier,
        _semanticIdForElement(element, session),
      ]),
      tooltip: _firstNonEmpty(<String?>[
        semantics?.tooltip,
        _tooltipForElement(element, session),
      ]),
      externalLabel: externalInputLabel,
    );
  }

  _TargetMetadata _extractPassiveMetadata(
    Element element, {
    required CockpitSemanticsTargetInfo? semantics,
    required _DiscoverySession session,
  }) {
    final selfText = _passiveTextForElement(element);
    return _TargetMetadata(
      text: selfText,
      keyValue: _keyValueForElement(element),
      semanticId: _firstNonEmpty(<String?>[
        semantics?.identifier,
        _semanticIdForElement(element, session),
      ]),
      tooltip: _firstNonEmpty(<String?>[
        semantics?.tooltip,
        _tooltipForElement(element, session),
      ]),
    );
  }

  String? _interactiveTextForElement(
    Element element,
    _DiscoverySession session,
  ) {
    if (_isObscuredTextInput(element)) {
      return _inputLabelForElement(element, session);
    }
    return _firstNonEmpty(<String?>[
      policy.extractText?.call(element),
      _textFromWidget(element.widget),
      _collectDescendantText(element),
      _inputLabelForElement(element, session),
    ]);
  }

  String? _passiveTextForElement(Element element) {
    final obscured = _isObscuredTextInput(element);
    return _firstNonEmpty(<String?>[
      policy.extractText?.call(element),
      if (!obscured) _textFromWidget(element.widget),
      _textFromSemanticsWidget(element.widget, includeValue: !obscured),
      _inputLabelFromWidget(element.widget),
    ]);
  }

  String? _textFromSemanticsWidget(Widget widget, {bool includeValue = true}) {
    if (widget is! Semantics) {
      return null;
    }
    return _firstNonEmpty(<String?>[
      _normalizeText(widget.properties.label),
      if (includeValue) _normalizeText(widget.properties.value),
      _normalizeText(widget.properties.hint),
    ]);
  }

  String? _textFromWidget(Widget widget) {
    if (widget is Text) {
      return _normalizeReadableText(
        widget.data ?? widget.textSpan?.toPlainText(),
      );
    }
    if (widget is RichText) {
      return _normalizeReadableText(widget.text.toPlainText());
    }
    if (widget is EditableText) {
      if (widget.obscureText) {
        return null;
      }
      return _normalizeReadableText(widget.controller.text);
    }
    if (widget is TextField) {
      if (widget.obscureText) {
        return _normalizeReadableText(
          widget.decoration?.labelText ?? widget.decoration?.hintText,
        );
      }
      return _normalizeReadableText(
        widget.controller?.text.isNotEmpty == true
            ? widget.controller?.text
            : widget.decoration?.labelText ?? widget.decoration?.hintText,
      );
    }
    if (widget is TextFormField) {
      final controllerText = widget.controller?.text;
      return _normalizeReadableText(
        controllerText != null && controllerText.isNotEmpty
            ? controllerText
            : widget.initialValue,
      );
    }
    if (widget is CupertinoTextField) {
      if (widget.obscureText) {
        return _normalizeReadableText(widget.placeholder);
      }
      return _normalizeReadableText(
        widget.controller?.text.isNotEmpty == true
            ? widget.controller?.text
            : widget.placeholder,
      );
    }
    if (widget is CupertinoSearchTextField) {
      return _normalizeReadableText(
        widget.controller?.text.isNotEmpty == true
            ? widget.controller?.text
            : widget.placeholder ?? 'Search',
      );
    }
    return null;
  }

  String? _inputLabelForElement(Element element, _DiscoverySession session) {
    final selfLabel = _inputLabelFromWidget(element.widget);
    if (selfLabel != null) {
      return selfLabel;
    }
    final descendantLabel = _inputLabelFromDescendantTextField(element);
    if (descendantLabel != null) {
      return descendantLabel;
    }
    return _inheritedInputLabelForElement(element, session);
  }

  /// First input label found among [element]'s ancestors (nearest → root),
  /// memoized per session and derived parent-first during the DFS.
  String? _inheritedInputLabelForElement(
    Element element,
    _DiscoverySession session,
  ) {
    final memo = session.inheritedInputLabels;
    if (memo.containsKey(element)) {
      return memo[element];
    }
    String? result;
    for (final ancestor in _ancestorChainFor(element)) {
      final label = _inputLabelFromWidget(ancestor.widget);
      if (label != null) {
        result = label;
        break;
      }
    }
    memo[element] = result;
    return result;
  }

  String? _inputLabelFromWidget(Widget widget) {
    if (widget is TextField) {
      return _normalizeText(
        widget.decoration?.labelText ?? widget.decoration?.hintText,
      );
    }
    if (widget is CupertinoTextField) {
      return _normalizeText(widget.placeholder);
    }
    if (widget is CupertinoSearchTextField) {
      return _normalizeText(widget.placeholder ?? 'Search');
    }
    return null;
  }

  String? _inputErrorForElement(Element element, _DiscoverySession session) {
    final selfError = _inputErrorFromWidget(element.widget);
    if (selfError != null) return selfError;

    String? error;
    void visit(Element candidate) {
      if (error != null || !candidate.mounted) return;
      error = _inputErrorFromWidget(candidate.widget);
      if (error == null) candidate.visitChildElements(visit);
    }

    element.visitChildElements(visit);
    if (error != null) return error;
    return _inheritedInputErrorForElement(element, session);
  }

  /// First input error found among [element]'s ancestors (nearest → root),
  /// memoized per session and derived parent-first during the DFS.
  String? _inheritedInputErrorForElement(
    Element element,
    _DiscoverySession session,
  ) {
    final memo = session.inheritedInputErrors;
    if (memo.containsKey(element)) {
      return memo[element];
    }
    String? result;
    for (final ancestor in _ancestorChainFor(element)) {
      final error = _inputErrorFromWidget(ancestor.widget);
      if (error != null) {
        result = error;
        break;
      }
    }
    memo[element] = result;
    return result;
  }

  String? _inputErrorFromWidget(Widget widget) {
    final errorText = switch (widget) {
      TextField(:final decoration) => decoration?.errorText,
      _ => null,
    };
    return _normalizeText(errorText);
  }

  String? _joinTextSignals(Iterable<String?> signals) {
    final normalized = signals
        .map(_normalizeText)
        .whereType<String>()
        .toSet()
        .toList(growable: false);
    return normalized.isEmpty ? null : normalized.join(' ');
  }

  String? _inputLabelFromDescendantTextField(Element element) {
    String? label;

    void visit(Element candidate) {
      if (label != null || !candidate.mounted) {
        return;
      }
      label = _inputLabelFromWidget(candidate.widget);
      if (label != null) {
        return;
      }
      candidate.visitChildElements(visit);
    }

    element.visitChildElements(visit);
    return label;
  }

  String? _stableKeyValue(Key? key) {
    final value = switch (key) {
      ValueKey<Object?>(value: final value) => _normalizeText(
        value?.toString(),
      ),
      ObjectKey(value: final value) => _normalizeText(value.toString()),
      _ => null,
    };
    if (value == null || value.startsWith('_')) {
      return null;
    }
    return value;
  }

  String? _semanticIdForElement(Element element, _DiscoverySession session) {
    if (session.semanticIds.containsKey(element)) {
      return session.semanticIds[element];
    }
    final ownValue =
        _normalizeText(policy.extractSemanticId?.call(element)) ??
        _semanticIdFromWidget(element.widget);
    if (ownValue != null) {
      session.semanticIds[element] = ownValue;
      return ownValue;
    }

    final pendingChain = <Element>[element];
    String? resolved;
    for (final ancestor in _ancestorChainFor(element)) {
      if (_separatesSemanticChildren(ancestor.widget)) {
        break;
      }
      if (session.semanticIds.containsKey(ancestor)) {
        resolved = session.semanticIds[ancestor];
        break;
      }
      final value =
          _normalizeText(policy.extractSemanticId?.call(ancestor)) ??
          _semanticIdFromWidget(ancestor.widget);
      if (value != null) {
        resolved = value;
        session.semanticIds[ancestor] = value;
        break;
      }
      pendingChain.add(ancestor);
    }
    for (final pending in pendingChain) {
      session.semanticIds[pending] = resolved;
    }
    return resolved;
  }

  String? _semanticIdFromWidget(Widget widget) {
    if (widget is Semantics) {
      return _firstNonEmpty(<String?>[
        _normalizeText(widget.properties.identifier),
        _normalizeText(widget.properties.label),
        _normalizeText(widget.properties.hint),
      ]);
    }
    return null;
  }

  String? _tooltipForElement(Element element, _DiscoverySession session) {
    if (session.tooltips.containsKey(element)) {
      return session.tooltips[element];
    }
    final ownValue =
        _normalizeText(policy.extractTooltip?.call(element)) ??
        _tooltipFromWidget(element.widget);
    if (ownValue != null) {
      session.tooltips[element] = ownValue;
      return ownValue;
    }

    final pendingChain = <Element>[element];
    String? resolved;
    for (final ancestor in _ancestorChainFor(element)) {
      if (_separatesSemanticChildren(ancestor.widget)) {
        break;
      }
      if (session.tooltips.containsKey(ancestor)) {
        resolved = session.tooltips[ancestor];
        break;
      }
      final value =
          _normalizeText(policy.extractTooltip?.call(ancestor)) ??
          _tooltipFromWidget(ancestor.widget);
      if (value != null) {
        resolved = value;
        session.tooltips[ancestor] = value;
        break;
      }
      pendingChain.add(ancestor);
    }
    for (final pending in pendingChain) {
      session.tooltips[pending] = resolved;
    }
    return resolved;
  }

  String? _keyValueForElement(Element element) {
    final customKey = _normalizeText(policy.extractKey?.call(element));
    if (customKey != null) {
      return customKey;
    }
    return _stableKeyValue(element.widget.key);
  }

  bool _separatesSemanticChildren(Widget widget) =>
      widget is Semantics && widget.explicitChildNodes;

  String? _tooltipFromWidget(Widget widget) {
    if (widget is Tooltip) {
      return _normalizeText(widget.message);
    }
    if (widget is Semantics) {
      return _normalizeText(widget.properties.tooltip);
    }
    return null;
  }

  String _publicTypeNameForElement(Element element, _DiscoverySession session) {
    final widget = element.widget;
    if (widget is TextButton) {
      return 'TextButton';
    }
    if (widget is ElevatedButton) {
      return 'ElevatedButton';
    }
    if (widget is FilledButton) {
      return 'FilledButton';
    }
    if (widget is OutlinedButton) {
      return 'OutlinedButton';
    }
    if (widget is ButtonStyleButton) {
      return 'ButtonStyleButton';
    }
    if (widget is IconButton) {
      return 'IconButton';
    }
    if (widget is FloatingActionButton) {
      return 'FloatingActionButton';
    }
    if (widget is ListTile) {
      return 'ListTile';
    }
    if (widget is ActionChip) {
      return 'ActionChip';
    }
    if (widget is CupertinoButton) {
      return 'CupertinoButton';
    }
    if (widget is CupertinoListTile) {
      return 'CupertinoListTile';
    }
    if (widget is ChoiceChip) {
      return 'ChoiceChip';
    }
    if (widget is FilterChip) {
      return 'FilterChip';
    }
    if (widget is InputChip) {
      return 'InputChip';
    }
    if (widget is CheckboxListTile) {
      return 'CheckboxListTile';
    }
    if (widget is Checkbox) {
      return 'Checkbox';
    }
    if (widget is SwitchListTile) {
      return 'SwitchListTile';
    }
    if (widget is Switch) {
      return 'Switch';
    }
    if (widget is CupertinoCheckbox) {
      return 'CupertinoCheckbox';
    }
    if (widget is CupertinoSwitch) {
      return 'CupertinoSwitch';
    }
    if (widget is CupertinoRadio) {
      return 'CupertinoRadio';
    }
    if (widget is CupertinoSlider) {
      return 'CupertinoSlider';
    }
    if (widget is CupertinoTextField) {
      return 'CupertinoTextField';
    }
    if (widget is CupertinoSearchTextField) {
      return 'CupertinoSearchTextField';
    }
    if (widget is CupertinoSegmentedControl) {
      return 'CupertinoSegmentedControl';
    }
    if (widget is CupertinoSlidingSegmentedControl) {
      return 'CupertinoSlidingSegmentedControl';
    }
    if (_cupertinoSegmentControlAncestor(element, session) != null) {
      return 'CupertinoSegment';
    }
    if (widget is TextField) {
      return 'TextField';
    }
    if (widget is TextFormField) {
      return 'TextFormField';
    }
    if (widget is EditableText) {
      return 'EditableText';
    }
    return _typeNameFor(element, session);
  }

  /// Memoized per discovery session: the segment-control ancestor scan is
  /// pure w.r.t. (element, session) and consulted by several handler-family
  /// members (tap handler, control state, public type name) per element.
  Element? _materialSegmentControlAncestor(
    Element element,
    _DiscoverySession session,
  ) {
    final memo = session.materialSegmentAncestors;
    if (memo.containsKey(element)) {
      return memo[element];
    }
    Element? result;
    for (final ancestor in _ancestorChainFor(element)) {
      if (ancestor.widget is SegmentedButton) {
        result = ancestor;
        break;
      }
    }
    memo[element] = result;
    return result;
  }

  Element? _cupertinoSegmentControlAncestor(
    Element element,
    _DiscoverySession session,
  ) {
    final memo = session.cupertinoSegmentAncestors;
    if (memo.containsKey(element)) {
      return memo[element];
    }
    Element? result;
    for (final ancestor in _ancestorChainFor(element)) {
      if (_isCupertinoSegmentControlWidget(ancestor.widget)) {
        result = ancestor;
        break;
      }
    }
    memo[element] = result;
    return result;
  }

  bool _isCupertinoSegmentControlWidget(Widget widget) =>
      widget is CupertinoSegmentedControl ||
      widget is CupertinoSlidingSegmentedControl;

  String? _collectDescendantText(Element element) {
    final values = _collectDescendantTextParts(element);
    return values.isEmpty ? null : values.join(' ');
  }

  Set<String> _locatorTextParts(
    Element element, {
    required String? primaryText,
  }) {
    final primary = _normalizeText(primaryText);
    return _collectDescendantTextParts(
      element,
    ).where((part) => part != primary).toSet();
  }

  List<String> _collectDescendantTextParts(Element element) {
    if (_isObscuredTextInput(element)) {
      return const <String>[];
    }
    final values = <String>{};

    void visit(Element child) {
      if (values.length >= 3) {
        return;
      }
      if (_isObscuredTextInput(child)) {
        return;
      }
      final text = _textFromWidget(child.widget);
      if (text != null && text.isNotEmpty) {
        values.add(text);
        return;
      }
      child.visitChildElements(visit);
    }

    element.visitChildElements(visit);
    return values.toList(growable: false);
  }

  String _registrationId({
    required String? routeName,
    required String path,
    required String typeName,
    required String? bestLabel,
  }) {
    final routeSegment = _slugify(routeName ?? 'unknown');
    final typeSegment = _slugify(typeName);
    final labelSegment = _slugify(bestLabel ?? typeName);
    final readable = <String>[
      'native',
      _boundedSegment(routeSegment, maxLength: 18),
      _boundedSegment(typeSegment, maxLength: 24),
      _boundedSegment(labelSegment, maxLength: 24),
    ].join('.');
    return '$readable.${_stableHashHex('$routeName|$typeName|$bestLabel|$path')}';
  }

  static final Map<String, String> _slugCache = <String, String>{};
  static const int _slugCacheLimit = 4096;

  String _slugify(String value) {
    final cached = _slugCache[value];
    if (cached != null) {
      return cached;
    }
    final slug = _computeSlug(value);
    if (_slugCache.length < _slugCacheLimit) {
      _slugCache[value] = slug;
    }
    return slug;
  }

  String _computeSlug(String value) {
    final buffer = StringBuffer();
    var lastWasDash = true;
    for (final codeUnit in value.toLowerCase().codeUnits) {
      final isAlphaNumeric =
          (codeUnit >= 48 && codeUnit <= 57) ||
          (codeUnit >= 97 && codeUnit <= 122);
      if (isAlphaNumeric) {
        buffer.writeCharCode(codeUnit);
        lastWasDash = false;
      } else if (!lastWasDash) {
        buffer.write('-');
        lastWasDash = true;
      }
    }
    final raw = buffer.toString();
    var end = raw.length;
    while (end > 0 && raw.codeUnitAt(end - 1) == 0x2d) {
      end -= 1;
    }
    final slug = end == raw.length ? raw : raw.substring(0, end);
    return slug.isEmpty ? 'value' : slug;
  }

  String _boundedSegment(String value, {required int maxLength}) {
    if (value.length <= maxLength) {
      return value;
    }
    return value.substring(0, maxLength).replaceAll(_trailingSlugDashes, '');
  }

  String _stableHashHex(String value) {
    var hash = 0x811c9dc5;
    for (final codeUnit in value.codeUnits) {
      hash ^= codeUnit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  String? _firstNonEmpty(List<String?> candidates) {
    for (final candidate in candidates) {
      final normalized = _normalizeText(candidate);
      if (normalized != null) {
        return normalized;
      }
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

  String? _normalizeReadableText(String? value) {
    if (value == null) return null;
    final withoutIconGlyphs = String.fromCharCodes(
      value.runes.where((rune) => !_isPrivateUseCodePoint(rune)),
    );
    return _normalizeText(withoutIconGlyphs);
  }

  bool _isPrivateUseCodePoint(int rune) =>
      (rune >= 0xe000 && rune <= 0xf8ff) ||
      (rune >= 0xf0000 && rune <= 0xffffd) ||
      (rune >= 0x100000 && rune <= 0x10fffd);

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
}

final class _TargetMetadata {
  const _TargetMetadata({
    this.text,
    this.keyValue,
    this.semanticId,
    this.tooltip,
    this.externalLabel,
  });

  final String? text;
  final String? keyValue;
  final String? semanticId;
  final String? tooltip;
  final String? externalLabel;

  String? get displayLabel => text ?? semanticId ?? tooltip ?? keyValue;
}

final class _DelegatedSelectionSummary {
  const _DelegatedSelectionSummary({this.state, this.ambiguous = false});

  final CockpitControlState? state;
  final bool ambiguous;

  _DelegatedSelectionSummary merge(_DelegatedSelectionSummary other) {
    if (ambiguous || other.ambiguous) {
      return const _DelegatedSelectionSummary(ambiguous: true);
    }
    if (state == null) {
      return other;
    }
    if (other.state == null) {
      return this;
    }
    return const _DelegatedSelectionSummary(ambiguous: true);
  }
}

final class _ScrollableLocatorMetadata {
  const _ScrollableLocatorMetadata({this.path, this.keyValue, this.typeName});

  final String? path;
  final String? keyValue;
  final String? typeName;
}

/// Offstage and viewport state inherited along the discovery DFS.
final class _ElementAncestryCache {
  final Map<Element, Element?> _parents = Map<Element, Element?>.identity();
  final Map<Element, int> _depths = Map<Element, int>.identity();

  int _depthOf(Element element) {
    final cached = _depths[element];
    if (cached != null) {
      return cached;
    }
    final chain = <Element>[];
    var current = element;
    int baseDepth = 0;
    while (true) {
      final known = _depths[current];
      if (known != null) {
        baseDepth = known;
        break;
      }
      chain.add(current);
      Element? parent;
      current.visitAncestorElements((ancestor) {
        parent = ancestor;
        return false;
      });
      _parents[current] = parent;
      if (parent == null) {
        baseDepth = -1;
        break;
      }
      current = parent!;
    }
    for (var index = chain.length - 1; index >= 0; index -= 1) {
      baseDepth += 1;
      _depths[chain[index]] = baseDepth;
    }
    return _depths[element]!;
  }

  bool areRelated(Element left, Element right) {
    if (identical(left, right)) {
      return true;
    }
    var leftDepth = _depthOf(left);
    var rightDepth = _depthOf(right);
    var leftCursor = left;
    var rightCursor = right;
    if (leftDepth == rightDepth) {
      return false;
    }
    if (leftDepth > rightDepth) {
      while (leftDepth > rightDepth) {
        final parent = _parents[leftCursor];
        if (parent == null) return false;
        leftCursor = parent;
        leftDepth -= 1;
      }
      return identical(leftCursor, rightCursor);
    }
    while (rightDepth > leftDepth) {
      final parent = _parents[rightCursor];
      if (parent == null) return false;
      rightCursor = parent;
      rightDepth -= 1;
    }
    return identical(leftCursor, rightCursor);
  }
}

final class _InheritedDiscoveryScope {
  const _InheritedDiscoveryScope({
    required this.ancestorHidden,
    required this.pointerBlocked,
    required this.effectiveViewport,
    this.routeScope,
    this.coveredByOpaqueOverlay = false,
  });

  /// Whether any ancestor is an active Offstage (subtree invisible).
  final bool ancestorHidden;

  /// Whether an ancestor prevents its descendants from receiving UI input.
  final bool pointerBlocked;

  /// Viewport bounds clipped by all enclosing scrollable boundaries.
  final Rect? effectiveViewport;

  /// The nearest modal route reported by Flutter's public route state.
  final _CockpitRouteScope? routeScope;

  /// Whether an opaque non-ModalRoute OverlayEntry occludes this subtree.
  final bool coveredByOpaqueOverlay;

  _InheritedDiscoveryScope withCoveredByOpaqueOverlay() {
    if (coveredByOpaqueOverlay) {
      return this;
    }
    return _InheritedDiscoveryScope(
      ancestorHidden: ancestorHidden,
      pointerBlocked: pointerBlocked,
      effectiveViewport: effectiveViewport,
      routeScope: routeScope,
      coveredByOpaqueOverlay: true,
    );
  }

  _InheritedDiscoveryScope scopeForChildren(
    Element element, {
    required Rect? effectiveViewport,
  }) {
    final widget = element.widget;
    final hidden =
        ancestorHidden ||
        (widget is Offstage && widget.offstage) ||
        cockpitVisibilityForWidget(widget) == false;
    final pointerBlocked =
        this.pointerBlocked || _blocksPointerForDescendants(widget);
    final routeScope = _cockpitRouteScopeForWidget(widget) ?? this.routeScope;
    if (hidden == ancestorHidden &&
        pointerBlocked == this.pointerBlocked &&
        identical(effectiveViewport, this.effectiveViewport) &&
        identical(routeScope, this.routeScope)) {
      return this;
    }
    return _InheritedDiscoveryScope(
      ancestorHidden: hidden,
      pointerBlocked: pointerBlocked,
      effectiveViewport: effectiveViewport,
      routeScope: routeScope,
      coveredByOpaqueOverlay: coveredByOpaqueOverlay,
    );
  }
}

bool _blocksPointerForDescendants(Widget widget) => switch (widget) {
  IgnorePointer(:final ignoring) => ignoring,
  AbsorbPointer(:final absorbing) => absorbing,
  _ => false,
};

final class _CockpitRouteScope {
  const _CockpitRouteScope({required this.routeName, required this.isCurrent});

  final String? routeName;
  final bool isCurrent;
}

_CockpitRouteScope? _cockpitRouteScopeForWidget(Widget widget) {
  // Flutter's modal route marker is a private InheritedModel, so read its
  // public route fields dynamically without registering a dependency during
  // discovery. Registering dependencies here would make tree scans mutate the
  // build graph and can invalidate an in-progress build.
  if (widget is! InheritedModel<dynamic>) {
    return null;
  }
  try {
    final dynamic modalScopeStatus = widget;
    final dynamic route = modalScopeStatus.route;
    final dynamic isCurrent = modalScopeStatus.isCurrent;
    if (route is! ModalRoute<dynamic> || isCurrent is! bool) {
      return null;
    }
    return _CockpitRouteScope(
      routeName: route.settings.name?.trim(),
      isCurrent: isCurrent,
    );
  } on Object {
    return null;
  }
}

String? _effectiveDiscoveryRouteName(
  _CockpitRouteScope? routeScope, {
  required String? fallbackRouteName,
  bool preserveUnnamedRoute = false,
}) {
  if (routeScope == null) {
    return fallbackRouteName;
  }
  final routeName = routeScope.routeName;
  if (routeName == null || routeName.isEmpty) {
    if (routeScope.isCurrent) {
      return fallbackRouteName;
    }
    // A covered unnamed route keeps the discovering surface's route identity
    // so overlay-covered pages stay addressable by the page route name.
    return preserveUnnamedRoute ? fallbackRouteName : null;
  }
  if (routeName == '/' &&
      routeScope.isCurrent &&
      fallbackRouteName != null &&
      fallbackRouteName != '/') {
    return fallbackRouteName;
  }
  return routeName;
}

/// Per-discovery-pass memo so ancestor-derived metadata (locator paths,
/// inherited semantic ids and tooltips) is computed at most once per element.
final class _DiscoverySession {
  /// Global paint bounds per element (null = no RenderBox / no size yet),
  /// shared by every geometry question in one synchronous discovery pass.
  final Map<Element, Rect?> globalBounds = Map<Element, Rect?>.identity();

  /// Root-space transform per render object, threaded edge-by-edge so every
  /// render edge's paint transform is applied once per session.
  final Map<RenderObject, Matrix4> globalTransforms =
      Map<RenderObject, Matrix4>.identity();

  final Map<Element, _LocatorPathNode> pathNodes =
      Map<Element, _LocatorPathNode>.identity();
  final Map<Element, String> locatorPaths = Map<Element, String>.identity();
  final Map<Element, String?> semanticIds = Map<Element, String?>.identity();
  final Map<Element, String?> tooltips = Map<Element, String?>.identity();
  final Map<Element, _DelegatedSelectionSummary> selectionSummaries =
      Map<Element, _DelegatedSelectionSummary>.identity();
  final Map<Element, _DelegatedSelectionSummary> blockedSelectionSummaries =
      Map<Element, _DelegatedSelectionSummary>.identity();

  /// Memoized `widget.runtimeType.toString()` per element.
  final Map<Element, String> typeNames = Map<Element, String>.identity();

  /// Segment-control ancestor lookups (null = no such ancestor) shared by
  /// the tap handler, control state, and public type name resolutions.
  final Map<Element, Element?> cupertinoSegmentAncestors =
      Map<Element, Element?>.identity();
  final Map<Element, Element?> materialSegmentAncestors =
      Map<Element, Element?>.identity();

  /// Nearest scrollable boundary per element (null = none above).
  final Map<Element, Element?> nearestScrollables =
      Map<Element, Element?>.identity();

  /// Child control elements already absorbed into an enclosing
  /// [CockpitTargetMeta] target so they are not emitted twice.
  final Set<Element> absorbedMetaElements = Set<Element>.identity();

  /// First non-empty key on a scrollable or its ancestors, per element.
  final Map<Element, String?> scrollableKeyValues =
      Map<Element, String?>.identity();

  /// Ancestor-inherited input labels/errors (null = none above).
  final Map<Element, String?> inheritedInputLabels =
      Map<Element, String?>.identity();
  final Map<Element, String?> inheritedInputErrors =
      Map<Element, String?>.identity();

  /// Locator ancestor records (null = the ancestor is filtered out) and
  /// assembled ancestor lists, keyed by route name as well because each
  /// record embeds the discovering target's effective route name: shared
  /// ancestors under different route scopes must not reuse each other's
  /// entries.
  final Map<({Element element, String? routeName}), CockpitSnapshotAncestor?>
  locatorAncestorRecords =
      <({Element element, String? routeName}), CockpitSnapshotAncestor?>{};
  final Map<
    ({Element element, String? routeName}),
    List<CockpitSnapshotAncestor>
  >
  locatorAncestorLists =
      <({Element element, String? routeName}), List<CockpitSnapshotAncestor>>{};
}

/// Parent-linked locator path segment chain shared across sibling subtrees.
final class _LocatorPathNode {
  const _LocatorPathNode(this.parent, this.segment);

  static const _LocatorPathNode root = _LocatorPathNode(null, null);

  final _LocatorPathNode? parent;
  final String? segment;

  List<String> toSegments() {
    final reversed = <String>[];
    _LocatorPathNode? node = this;
    while (node != null) {
      final segment = node.segment;
      if (segment != null) {
        reversed.add(segment);
      }
      node = node.parent;
    }
    return reversed.reversed.toList(growable: false);
  }
}
