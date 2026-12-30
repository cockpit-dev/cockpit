import 'package:flutter/cupertino.dart' show CupertinoTextField;
import 'package:flutter/material.dart';

import 'cockpit_runtime_tree_visibility.dart';
import 'cockpit_snapshot.dart';
import 'cockpit_target.dart';

final class CockpitWidgetTreeBuilder {
  const CockpitWidgetTreeBuilder();

  CockpitWidgetTree build({
    required Element root,
    required String? route,
    required List<CockpitTarget> targets,
    required CockpitWidgetTreeOptions options,
  }) {
    final targetsByElement = _targetsByElement(targets);
    final rawNodes = <_RawWidgetNode>[];
    final maxDepth = options.depth;
    final maxNodes = options.maxNodes;
    final profile = options.profile;
    final canPruneTraversalByMaxNodes =
        profile == CockpitWidgetTreeProfile.full ||
        profile == CockpitWidgetTreeProfile.standard;
    final includedDuringWalk = canPruneTraversalByMaxNodes
        ? Set<_RawWidgetNode>.identity()
        : null;
    final rootOffstage = _isOffstage(root);
    final rootAncestorHidden = !cockpitIsVisibleInRuntimeTree(root);
    var nextNode = 0;
    var truncatedDuringWalk = false;

    void visit(
      Element element, {
      required _RawWidgetNode? parent,
      required int depth,
      required int? scroll,
      required bool ancestorOffstage,
      required bool ancestorHidden,
      required String? inheritedSecret,
    }) {
      if (truncatedDuringWalk || !element.mounted) return;
      if (maxDepth != null && depth > maxDepth) return;

      final widget = element.widget;
      final type = widget.runtimeType.toString();
      final isPublic = _isPublicStructureWidget(widget, type);
      final target = targetsByElement[element];
      final obscuredInfo = _obscuredTextInfoForWidget(widget, target);
      final activeSecret = obscuredInfo.secret ?? inheritedSecret;
      final offstage =
          ancestorOffstage || (widget is Offstage && widget.offstage);
      final isScrollable =
          element is StatefulElement && element.state is ScrollableState;

      if (includedDuringWalk != null) {
        final qualifies = profile == CockpitWidgetTreeProfile.full || isPublic;
        if (qualifies && includedDuringWalk.length >= maxNodes) {
          truncatedDuringWalk = true;
          return;
        }
      }

      final nodeId = nextNode++;
      final node = _RawWidgetNode(
        node: nodeId,
        element: element,
        parent: parent,
        depth: depth,
        target: target,
        scroll: isScrollable ? nodeId : scroll,
        route: route,
        type: type,
        isPublicStructure: isPublic,
        offstage: offstage,
        ancestorHidden: ancestorHidden,
        obscuresOwnValue: obscuredInfo.obscuresOwnValue,
        obscuredSecret: activeSecret,
      );
      rawNodes.add(node);
      if (includedDuringWalk != null &&
          (profile == CockpitWidgetTreeProfile.full || isPublic)) {
        includedDuringWalk.add(node);
      }

      if (maxDepth != null && depth >= maxDepth) return;

      final childAncestorHidden =
          ancestorHidden || cockpitHidesRuntimeSubtree(element);
      element.visitChildElements((child) {
        if (truncatedDuringWalk) return;
        visit(
          child,
          parent: node,
          depth: depth + 1,
          scroll: node.scroll,
          ancestorOffstage: offstage,
          ancestorHidden: childAncestorHidden,
          inheritedSecret: activeSecret,
        );
      });
    }

    visit(
      root,
      parent: null,
      depth: 0,
      scroll: null,
      ancestorOffstage: rootOffstage,
      ancestorHidden: rootAncestorHidden,
      inheritedSecret: null,
    );

    final included = includedDuringWalk ?? _includedNodes(rawNodes, options);
    final selected = <_RawWidgetNode>[];
    for (final raw in rawNodes) {
      if (!included.contains(raw)) continue;
      if (selected.length >= maxNodes) break;
      selected.add(raw);
    }

    final viewport = selected.isEmpty ? null : _boundsFor(root)?.rect;
    final emitted = <CockpitWidgetNode>[];
    var visibleCount = 0;
    for (final raw in selected) {
      final bounds = _boundsFor(raw.element);
      final visible = _isVisibleFromBounds(
        ancestorHidden: raw.ancestorHidden,
        bounds: bounds,
        viewport: viewport,
      );
      if (visible) {
        visibleCount += 1;
      }
      emitted.add(
        raw.toNode(
          profile: profile,
          maxProps: options.maxProps,
          included: included,
          bounds: bounds,
          visible: visible,
        ),
      );
    }

    return CockpitWidgetTree(
      profile: profile,
      total: rawNodes.length,
      visible: visibleCount,
      truncated: truncatedDuringWalk || included.length > emitted.length,
      under: options.under,
      depth: options.depth,
      nodes: emitted,
    );
  }

  Map<Element, CockpitTarget> _targetsByElement(List<CockpitTarget> targets) {
    final result = Map<Element, CockpitTarget>.identity();
    for (final target in targets) {
      final node = target.diagnosticNodeProvider?.call();
      if (node is! Element) continue;
      final current = result[node];
      if (current == null ||
          target.supportedCommands.length > current.supportedCommands.length) {
        result[node] = target;
      }
    }
    return result;
  }

  Set<_RawWidgetNode> _includedNodes(
    List<_RawWidgetNode> nodes,
    CockpitWidgetTreeOptions options,
  ) {
    final included = Set<_RawWidgetNode>.identity();
    for (final node in nodes.where((candidate) => candidate.isMeaningful)) {
      _includePublicChain(node, included);
    }
    if (nodes.isNotEmpty && included.isEmpty) {
      _includePublicChain(nodes.first, included);
    }
    return included;
  }

  void _includePublicChain(_RawWidgetNode node, Set<_RawWidgetNode> included) {
    _RawWidgetNode? current = node;
    while (current != null) {
      if (current.isPublicStructure || identical(current, node)) {
        included.add(current);
      }
      current = current.parent;
    }
  }
}

final class _RawWidgetNode {
  _RawWidgetNode({
    required this.node,
    required this.element,
    required this.parent,
    required this.depth,
    required this.target,
    required this.scroll,
    required this.route,
    required this.type,
    required this.isPublicStructure,
    required this.offstage,
    required this.ancestorHidden,
    required this.obscuresOwnValue,
    required this.obscuredSecret,
  }) : key = _stableKeyValue(element.widget.key),
       directText = _directText(element.widget),
       directTip = _directTip(element.widget);

  final int node;
  final Element element;
  final _RawWidgetNode? parent;
  final int depth;
  final CockpitTarget? target;
  final int? scroll;
  final String? route;
  final String type;
  final bool isPublicStructure;
  final String? key;
  final String? directText;
  final String? directTip;
  final bool offstage;
  final bool ancestorHidden;
  final bool obscuresOwnValue;
  final String? obscuredSecret;

  bool get isMeaningful {
    return target?.supportedCommands.isNotEmpty == true ||
        target?.cockpitId != null ||
        target?.semanticId != null ||
        key != null ||
        directText != null ||
        directTip != null ||
        element is StatefulElement &&
            (element as StatefulElement).state is ScrollableState;
  }

  CockpitWidgetNode toNode({
    required CockpitWidgetTreeProfile profile,
    required int maxProps,
    required Set<_RawWidgetNode> included,
    required _NodeBounds? bounds,
    required bool visible,
  }) {
    _RawWidgetNode? emittedParent = parent;
    while (emittedParent != null && !included.contains(emittedParent)) {
      emittedParent = emittedParent.parent;
    }
    final renderObject = element.findRenderObject();
    final full = profile == CockpitWidgetTreeProfile.full;
    final standard = profile != CockpitWidgetTreeProfile.minimal;
    final resolvedText = _sanitizedNodeText(
      rawText: directText ?? target?.text,
      widget: element.widget,
      obscuresOwnValue: obscuresOwnValue,
      obscuredSecret: obscuredSecret,
    );
    return CockpitWidgetNode(
      node: node,
      loc: target?.path,
      parent: emittedParent?.node,
      depth: depth,
      type: type,
      element: full ? element.runtimeType.toString() : null,
      state: full && element is StatefulElement
          ? (element as StatefulElement).state.runtimeType.toString()
          : null,
      render: standard ? renderObject?.runtimeType.toString() : null,
      cockpitId: target?.cockpitId,
      semanticId: target?.semanticId,
      key: target?.keyValue ?? key,
      text: resolvedText,
      tip: directTip ?? target?.tooltip,
      route: route,
      visible: visible,
      offstage: offstage,
      bounds: bounds?.toProtocol(includeConstraints: full),
      scroll: scroll,
      actions:
          target?.supportedCommands.toList(growable: false) ??
          const <CockpitCommandType>[],
      props: full
          ? _propertiesFor(
              element,
              maxProps: maxProps,
              obscuresOwnValue: obscuresOwnValue,
              obscuredSecret: obscuredSecret,
            )
          : const <CockpitWidgetProperty>[],
    );
  }
}

final class _NodeBounds {
  const _NodeBounds({required this.rect, required this.constraints});

  final Rect rect;
  final String? constraints;

  CockpitWidgetBounds toProtocol({required bool includeConstraints}) {
    return CockpitWidgetBounds(
      x: rect.left,
      y: rect.top,
      width: rect.width,
      height: rect.height,
      constraints: includeConstraints ? constraints : null,
    );
  }
}

bool _isPublicStructureWidget(Widget widget, String type) {
  if (type.startsWith('_')) return false;
  return widget is! InheritedWidget && widget is! ParentDataWidget;
}

({bool obscuresOwnValue, String? secret}) _obscuredTextInfoForWidget(
  Widget widget,
  CockpitTarget? target,
) {
  if (widget is EditableText && widget.obscureText) {
    final text = widget.controller.text;
    return (obscuresOwnValue: true, secret: text.isEmpty ? null : text);
  }
  if (widget is TextField && widget.obscureText) {
    final text = widget.controller?.text;
    return (
      obscuresOwnValue: true,
      secret: text == null || text.isEmpty ? null : text,
    );
  }
  if (widget is CupertinoTextField && widget.obscureText) {
    final text = widget.controller?.text;
    return (
      obscuresOwnValue: true,
      secret: text == null || text.isEmpty ? null : text,
    );
  }
  if (target?.control?.obscured == true) {
    return (obscuresOwnValue: true, secret: null);
  }
  return (obscuresOwnValue: false, secret: null);
}

String? _sanitizedNodeText({
  required String? rawText,
  required Widget widget,
  required bool obscuresOwnValue,
  required String? obscuredSecret,
}) {
  if (widget is EditableText && widget.obscureText) {
    return CockpitNetworkRedactor.masked;
  }
  if (rawText == null) return null;
  if (obscuredSecret != null && obscuredSecret.isNotEmpty) {
    final redacted = _redactSecret(
      rawText,
      secret: obscuredSecret,
      normalizedSecret: _normalize(obscuredSecret),
    );
    if (redacted != rawText) {
      return redacted;
    }
  }
  if (obscuresOwnValue &&
      widget is! TextField &&
      widget is! CupertinoTextField) {
    return CockpitNetworkRedactor.masked;
  }
  return rawText;
}

String _redactSecret(
  String value, {
  required String secret,
  required String? normalizedSecret,
}) {
  if (value == secret ||
      (normalizedSecret != null && value == normalizedSecret)) {
    return CockpitNetworkRedactor.masked;
  }
  // Avoid mangling unrelated descendant labels or diagnostic strings (e.g.
  // "Password" or "flex: 1") when a short 1-3 character secret is typed.
  if (secret.length < 4 &&
      (normalizedSecret == null || normalizedSecret.length < 4)) {
    return value;
  }
  var redacted = value;
  if (secret.length >= 4 && redacted.contains(secret)) {
    redacted = redacted.replaceAll(secret, CockpitNetworkRedactor.masked);
  }
  if (normalizedSecret != null &&
      normalizedSecret.length >= 4 &&
      redacted.contains(normalizedSecret)) {
    redacted = redacted.replaceAll(
      normalizedSecret,
      CockpitNetworkRedactor.masked,
    );
  }
  return redacted;
}

_NodeBounds? _boundsFor(Element element) {
  final renderObject = element.findRenderObject();
  if (renderObject is! RenderBox || !renderObject.attached) return null;
  try {
    if (!renderObject.hasSize) return null;
    final size = renderObject.size;
    final offset = renderObject.localToGlobal(Offset.zero);
    if (!size.width.isFinite ||
        !size.height.isFinite ||
        !offset.dx.isFinite ||
        !offset.dy.isFinite) {
      return null;
    }
    final constraints = renderObject.constraints;
    return _NodeBounds(
      rect: offset & size,
      constraints:
          'min:${constraints.minWidth.toStringAsFixed(1)}x${constraints.minHeight.toStringAsFixed(1)} '
          'max:${constraints.maxWidth.isFinite ? constraints.maxWidth.toStringAsFixed(1) : 'inf'}x'
          '${constraints.maxHeight.isFinite ? constraints.maxHeight.toStringAsFixed(1) : 'inf'}',
    );
  } on Object {
    return null;
  }
}

bool _isVisibleFromBounds({
  required bool ancestorHidden,
  required _NodeBounds? bounds,
  required Rect? viewport,
}) {
  if (ancestorHidden) return false;
  final rect = bounds?.rect;
  if (rect == null || rect.isEmpty) return false;
  return viewport == null || rect.overlaps(viewport);
}

bool _isOffstage(Element element) {
  var offstage =
      element.widget is Offstage && (element.widget as Offstage).offstage;
  if (offstage) return true;
  element.visitAncestorElements((ancestor) {
    final widget = ancestor.widget;
    if (widget is Offstage && widget.offstage) {
      offstage = true;
      return false;
    }
    return true;
  });
  return offstage;
}

String? _stableKeyValue(Key? key) {
  final value = switch (key) {
    ValueKey<Object?>(value: final value) => value,
    ObjectKey(value: final value) => value,
    _ => null,
  };
  if (value == null || value.runtimeType.toString().startsWith('_')) {
    return null;
  }
  return _normalize(value.toString());
}

String? _directText(Widget widget) {
  return switch (widget) {
    Text(data: final data, textSpan: final span) => _normalize(
      data ?? span?.toPlainText(),
    ),
    RichText(text: final span) => _normalize(span.toPlainText()),
    SelectableText(data: final data, textSpan: final span) => _normalize(
      data ?? span?.toPlainText(),
    ),
    _ => null,
  };
}

String? _directTip(Widget widget) {
  if (widget is! Tooltip) return null;
  return _normalize(widget.message ?? widget.richMessage?.toPlainText());
}

const Set<String> _obscuredSensitivePropertyNames = <String>{
  'controller',
  'text',
  'value',
  'initialValue',
};

List<CockpitWidgetProperty> _propertiesFor(
  Element element, {
  required int maxProps,
  required bool obscuresOwnValue,
  required String? obscuredSecret,
}) {
  if (maxProps <= 0) return const <CockpitWidgetProperty>[];
  final result = <CockpitWidgetProperty>[];
  final seen = <String>{};
  final normalizedSecret = obscuredSecret == null
      ? null
      : _normalize(obscuredSecret);
  try {
    for (final property in element.toDiagnosticsNode().getProperties()) {
      final name = _normalize(property.name);
      if (name == null || !seen.add(name)) continue;
      final String? value;
      if (obscuresOwnValue &&
          (_obscuredSensitivePropertyNames.contains(name) ||
              property.value is TextEditingController ||
              property.value is TextEditingValue)) {
        value = CockpitNetworkRedactor.masked;
      } else {
        var description = _normalize(property.toDescription(), maxLength: 240);
        if (description != null &&
            obscuredSecret != null &&
            obscuredSecret.isNotEmpty) {
          description = _redactSecret(
            description,
            secret: obscuredSecret,
            normalizedSecret: normalizedSecret,
          );
        }
        value = description;
      }
      if (value == null) continue;
      result.add(CockpitWidgetProperty(name: name, value: value));
      if (result.length >= maxProps) break;
    }
  } on Object {
    return List<CockpitWidgetProperty>.unmodifiable(result);
  }
  return List<CockpitWidgetProperty>.unmodifiable(result);
}

String? _normalize(String? value, {int maxLength = 512}) {
  final normalized = value?.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (normalized == null || normalized.isEmpty) return null;
  if (normalized.length <= maxLength) return normalized;
  return '${normalized.substring(0, maxLength - 1)}…';
}
