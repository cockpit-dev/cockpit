import 'package:flutter/widgets.dart';

/// Returns public Router providers in tree order, with nested routers last.
///
/// Each scan is intentionally explicit and bounded to the mounted runtime
/// tree. Route changes are then delivered by each provider's public listenable
/// contract; the root may repeat the scan while an asynchronously mounted
/// router has not appeared yet.
Iterable<RouteInformationProvider>
cockpitRouteInformationProvidersInRuntimeTree(Element rootElement) {
  final candidates = <({RouteInformationProvider provider, int depth})>[];

  void visit(Element element, int depth) {
    if (!element.mounted) {
      return;
    }
    final widget = element.widget;
    if (widget is Router<dynamic>) {
      final provider = widget.routeInformationProvider;
      if (provider != null) {
        candidates.add((provider: provider, depth: depth));
      }
    }
    element.visitChildElements((child) => visit(child, depth + 1));
  }

  visit(rootElement, 0);
  candidates.sort((left, right) => left.depth.compareTo(right.depth));
  return candidates.map((candidate) => candidate.provider);
}

Future<bool> cockpitMaybePopCurrentNavigator(Element rootElement) async {
  final candidates = <({NavigatorState state, int depth})>[];

  void visit(Element element, int depth) {
    if (!element.mounted) {
      return;
    }
    if (element is StatefulElement &&
        element.widget is Navigator &&
        element.state is NavigatorState &&
        cockpitIsVisibleInRuntimeTree(element)) {
      candidates.add((state: element.state as NavigatorState, depth: depth));
    }
    element.visitChildElements((child) => visit(child, depth + 1));
  }

  visit(rootElement, 0);
  candidates.sort((left, right) => right.depth.compareTo(left.depth));
  for (final candidate in candidates) {
    final navigator = candidate.state;
    if (navigator.mounted && navigator.canPop()) {
      return navigator.maybePop();
    }
  }
  return false;
}

bool cockpitIsVisibleInRuntimeTree(Element element) {
  if (!element.mounted) {
    return false;
  }

  if (!_isVisibleInAncestorTree(element)) {
    return false;
  }

  return true;
}

/// Whether [element] makes its complete descendant subtree inactive.
///
/// Tree walkers that already traverse from a visible root can use this once
/// per node instead of re-walking every node's ancestor chain.
bool cockpitHidesRuntimeSubtree(Element element) {
  final widget = element.widget;
  return (widget is Offstage && widget.offstage) ||
      cockpitVisibilityForWidget(widget) == false ||
      _belongsToInactiveModalRoute(widget);
}

/// Reads Flutter's internal visibility scope without depending on it or
/// registering an inherited-widget dependency during a tree scan.
///
/// [IndexedStack] and `Visibility` keep stateful children mounted and expose
/// their active state through the private `_VisibilityScope`. Treating that
/// scope as a first-class visibility signal prevents inactive layers from
/// being offered as actionable locator candidates.
bool? cockpitVisibilityForWidget(Widget widget) {
  if (widget.runtimeType.toString() != '_VisibilityScope') {
    return null;
  }
  try {
    final dynamic scope = widget;
    final value = scope.isVisible;
    return value is bool ? value : null;
  } on Object {
    return null;
  }
}

/// Whether [child] is an offstage entry covered by an opaque [OverlayEntry]
/// inside Flutter's internal overlay `_Theater`.
bool cockpitIsChildHiddenByOpaqueOverlay(Element parent, Element child) {
  final widget = parent.widget;
  if (widget is! MultiChildRenderObjectWidget ||
      widget.runtimeType.toString() != '_Theater') {
    return false;
  }
  try {
    final dynamic theater = widget;
    final skipCount = theater.skipCount;
    if (skipCount is! int || skipCount <= 0) {
      return false;
    }
    final children = widget.children;
    final limit = skipCount < children.length ? skipCount : children.length;
    for (var index = 0; index < limit; index += 1) {
      if (identical(children[index], child.widget)) {
        return true;
      }
    }
  } on Object {
    return false;
  }
  return false;
}

bool _isVisibleInAncestorTree(Element element) {
  var isVisible = true;
  var currentChild = element;
  element.visitAncestorElements((ancestor) {
    if (cockpitHidesRuntimeSubtree(ancestor) ||
        cockpitIsChildHiddenByOpaqueOverlay(ancestor, currentChild)) {
      isVisible = false;
      return false;
    }
    currentChild = ancestor;
    return true;
  });
  return isVisible;
}

bool _belongsToInactiveModalRoute(Widget widget) {
  if (widget is! InheritedModel<dynamic>) {
    return false;
  }
  try {
    final dynamic modalScopeStatus = widget;
    final dynamic route = modalScopeStatus.route;
    final dynamic isCurrent = modalScopeStatus.isCurrent;
    return route is ModalRoute<dynamic> && isCurrent is bool && !isCurrent;
  } on Object {
    return false;
  }
}
