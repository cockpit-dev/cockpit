import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter/cupertino.dart' show CupertinoTextField;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// Single-pass O(n) style inspector over a live Flutter [Element] tree.
final class CockpitStyleInspector {
  const CockpitStyleInspector._();

  static const int defaultMaxNodes = 150;
  static const int minMaxNodes = 1;
  static const int maxAllowedNodes = 500;
  static const CockpitNetworkRedactor _redactor = CockpitNetworkRedactor();

  /// Collects a bounded style snapshot starting from [root].
  ///
  /// Accumulates paint transforms top-down in a single pass instead of calling
  /// [RenderObject.getTransformTo] per node. Subtrees that are offscreen,
  /// zero-sized, offstage, or fully transparent are pruned early.
  static CockpitStyleSnapshot collect(
    Element root, {
    int maxNodes = defaultMaxNodes,
    Size? viewportSize,
    double devicePixelRatio = 1.0,
    Rect? filterRect,
    Matrix4? initialTransform,
  }) {
    final limit = maxNodes.clamp(minMaxNodes, maxAllowedNodes);
    final rootBox = root.findRenderObject();
    final effectiveViewportSize =
        viewportSize ??
        (rootBox is RenderBox && rootBox.hasSize
            ? rootBox.size
            : filterRect?.size ?? Size.zero);
    final fullViewport = Offset.zero & effectiveViewportSize;
    final clipRect = filterRect == null
        ? fullViewport
        : (viewportSize == null && (rootBox is! RenderBox || !rootBox.hasSize)
              ? filterRect
              : fullViewport.intersect(filterRect));

    var totalVisited = 0;
    var emittedCount = 0;
    var truncated = false;
    var nextId = 0;

    void visit(
      Element element, {
      required RenderObject? parentRenderObject,
      required Matrix4 parentTransform,
      required double inheritedOpacity,
      required bool inheritedObscured,
      required _PendingMeta pendingMeta,
      required List<CockpitStyleNode> sink,
    }) {
      if (!element.mounted) return;
      totalVisited += 1;

      final widget = element.widget;
      if (widget is Offstage && widget.offstage) return;

      final obscured = inheritedObscured || _isObscuredTextWidget(widget);
      final localMeta = _mergeMeta(pendingMeta, widget);

      if (element is! RenderObjectElement) {
        element.visitChildElements((child) {
          if (truncated) return;
          visit(
            child,
            parentRenderObject: parentRenderObject,
            parentTransform: parentTransform,
            inheritedOpacity: inheritedOpacity,
            inheritedObscured: obscured,
            pendingMeta: localMeta,
            sink: sink,
          );
        });
        return;
      }

      final ro = element.renderObject;
      if (!ro.attached) return;

      final localOpacity = _readOpacity(ro);
      final effectiveOpacity = localOpacity == null
          ? inheritedOpacity
          : inheritedOpacity * localOpacity;
      if (effectiveOpacity <= 0) return;

      if (ro is RenderBox && !ro.hasSize) return;
      if (ro is RenderBox && ro.size.isEmpty) return;

      final currentTransform = _advanceTransform(
        parentRenderObject,
        ro,
        parentTransform,
      );
      if (currentTransform == null) return;

      final bounds = _computeBounds(ro, currentTransform);
      if (bounds == null || bounds.isEmpty) return;
      final isOutsideClip = !clipRect.isEmpty && !clipRect.overlaps(bounds);
      if (isOutsideClip && _clipsChildrenToBounds(ro)) return;

      var extracted = _extractFacts(
        ro,
        localOpacity: localOpacity,
        obscured: obscured,
      );
      if (widget is ColoredBox) {
        final colored = CockpitStyleDecorationInfo(
          backgroundColor: _formatColor(widget.color),
        );
        extracted = extracted.withDecoration(
          _mergeDecoration(extracted.decoration, colored),
        );
      }
      final hasIdentity =
          localMeta.testId != null ||
          localMeta.key != null ||
          localMeta.role != null;
      final shouldEmit =
          !isOutsideClip && (extracted.hasStyleFacts || hasIdentity);

      if (!shouldEmit) {
        element.visitChildElements((child) {
          if (truncated) return;
          visit(
            child,
            parentRenderObject: ro,
            parentTransform: currentTransform,
            inheritedOpacity: effectiveOpacity,
            inheritedObscured: obscured,
            pendingMeta: const _PendingMeta(),
            sink: sink,
          );
        });
        return;
      }

      if (emittedCount >= limit) {
        truncated = true;
        return;
      }
      emittedCount += 1;

      final children = <CockpitStyleNode>[];
      final nodeId = 's${nextId++}';
      element.visitChildElements((child) {
        if (truncated) return;
        visit(
          child,
          parentRenderObject: ro,
          parentTransform: currentTransform,
          inheritedOpacity: effectiveOpacity,
          inheritedObscured: obscured,
          pendingMeta: const _PendingMeta(),
          sink: children,
        );
      });
      sink.add(
        CockpitStyleNode(
          id: nodeId,
          widgetType: localMeta.widgetType ?? widget.runtimeType.toString(),
          testId: localMeta.testId,
          key: localMeta.key,
          role: localMeta.role,
          rect: _toStyleRect(bounds),
          localPadding: extracted.localPadding,
          flexSpacing: extracted.flexSpacing,
          textStyle: extracted.textStyle,
          decoration: extracted.decoration,
          image: extracted.image,
          children: children,
        ),
      );
    }

    final rootNodes = <CockpitStyleNode>[];
    visit(
      root,
      parentRenderObject: null,
      parentTransform: initialTransform?.clone() ?? Matrix4.identity(),
      inheritedOpacity: 1,
      inheritedObscured: false,
      pendingMeta: const _PendingMeta(),
      sink: rootNodes,
    );

    return CockpitStyleSnapshot(
      viewportWidth: effectiveViewportSize.width,
      viewportHeight: effectiveViewportSize.height,
      devicePixelRatio: devicePixelRatio,
      totalVisited: totalVisited,
      truncated: truncated,
      nodes: rootNodes,
    );
  }

  /// Inspects a single target [element] for declarative `assertStyle` checks.
  ///
  /// For composite wrappers such as `Container` or `Image`, merges immediate
  /// unkeyed single-child style wrappers belonging to the same widget without
  /// pulling unrelated child content styles.
  static CockpitStyleNode? inspectElement(
    Element element, {
    double devicePixelRatio = 1.0,
  }) {
    if (!element.mounted || devicePixelRatio <= 0) return null;
    final ro = element.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) return null;

    final transform = ro.getTransformTo(null);
    final bounds = _computeBounds(ro, transform);
    if (bounds == null) return null;

    var obscured = _isObscuredTextWidget(element.widget);
    var meta = _mergeMeta(const _PendingMeta(), element.widget);
    if (!obscured || meta.testId == null || meta.role == null) {
      element.visitAncestorElements((ancestor) {
        final w = ancestor.widget;
        if (!obscured && _isObscuredTextWidget(w)) {
          obscured = true;
        }
        if (meta.testId == null &&
            w is Semantics &&
            w.properties.identifier != null) {
          meta = meta.copyWith(testId: w.properties.identifier);
        }
        if (meta.role == null && w is Semantics) {
          meta = meta.copyWith(role: _inferRole(w.properties));
        }
        return !(obscured && meta.testId != null && meta.role != null);
      });
    }

    CockpitStyleEdgeInsets? localPadding;
    double? flexSpacing;
    CockpitStyleTextInfo? textStyle;
    CockpitStyleDecorationInfo? decoration;
    CockpitStyleImageInfo? image;

    void mergeFrom(RenderObject target, {required bool allowContent}) {
      final facts = _extractFacts(
        target,
        localOpacity: _readOpacity(target),
        obscured: obscured,
      );
      localPadding ??= facts.localPadding;
      if (allowContent) {
        flexSpacing ??= facts.flexSpacing;
        textStyle ??= facts.textStyle;
        image ??= facts.image;
      }
      if (facts.decoration != null) {
        decoration = _mergeDecoration(decoration, facts.decoration!);
      }
    }

    mergeFrom(ro, allowContent: true);

    if (element.widget is ColoredBox) {
      final colored = CockpitStyleDecorationInfo(
        backgroundColor: _formatColor((element.widget as ColoredBox).color),
      );
      decoration = _mergeDecoration(decoration, colored);
    }

    final seenRenderObjects = Set<RenderObject>.identity()..add(ro);

    // Descend strictly through immediate unkeyed style/layout wrappers owned
    // by this widget (e.g. Container -> DecoratedBox -> Padding, Image -> RawImage).
    void inspectOwnWrappers(Element current, {required int depth}) {
      if (depth > 8) return;
      final children = <Element>[];
      current.visitChildElements(children.add);
      if (children.length != 1) return;
      final child = children.single;
      final childWidget = child.widget;
      if (childWidget.key != null) return;
      if (childWidget is Semantics &&
          childWidget.properties.identifier != null) {
        return;
      }
      if (childWidget is ColoredBox) {
        decoration = _mergeDecoration(
          decoration,
          CockpitStyleDecorationInfo(
            backgroundColor: _formatColor(childWidget.color),
          ),
        );
        if (child is RenderObjectElement) {
          seenRenderObjects.add(child.renderObject);
        }
        inspectOwnWrappers(child, depth: depth + 1);
        return;
      }
      final isWrapper =
          childWidget is DecoratedBox ||
          childWidget is Padding ||
          childWidget is ClipRRect ||
          childWidget is PhysicalModel ||
          childWidget is PhysicalShape ||
          childWidget is Opacity ||
          childWidget is AnimatedOpacity ||
          childWidget is ConstrainedBox ||
          childWidget is Semantics ||
          childWidget is ExcludeSemantics ||
          childWidget is MergeSemantics ||
          childWidget is Align ||
          childWidget is SizedBox;
      final isOwnContent =
          (element.widget is Text ||
                  element.widget is RichText ||
                  element.widget is SelectableText) &&
              childWidget is RichText ||
          element.widget is Image && childWidget is RawImage;
      if (!isWrapper && !isOwnContent) return;

      if (child is RenderObjectElement &&
          seenRenderObjects.add(child.renderObject)) {
        mergeFrom(child.renderObject, allowContent: isOwnContent);
      }
      if (!isOwnContent) {
        inspectOwnWrappers(child, depth: depth + 1);
      }
    }

    inspectOwnWrappers(element, depth: 0);

    return CockpitStyleNode(
      id: 's0',
      widgetType: element.widget.runtimeType.toString(),
      testId: meta.testId,
      key: meta.key,
      role: meta.role,
      rect: _toStyleRect(bounds),
      localPadding: localPadding,
      flexSpacing: flexSpacing,
      textStyle: textStyle,
      decoration: decoration,
      image: image,
    );
  }
}

final class _PendingMeta {
  const _PendingMeta({this.widgetType, this.testId, this.key, this.role});

  final String? widgetType;
  final String? testId;
  final String? key;
  final String? role;

  _PendingMeta copyWith({
    String? widgetType,
    String? testId,
    String? key,
    String? role,
  }) => _PendingMeta(
    widgetType: widgetType ?? this.widgetType,
    testId: testId ?? this.testId,
    key: key ?? this.key,
    role: role ?? this.role,
  );
}

final class _ExtractedFacts {
  const _ExtractedFacts({
    this.localPadding,
    this.flexSpacing,
    this.textStyle,
    this.decoration,
    this.image,
  });

  final CockpitStyleEdgeInsets? localPadding;
  final double? flexSpacing;
  final CockpitStyleTextInfo? textStyle;
  final CockpitStyleDecorationInfo? decoration;
  final CockpitStyleImageInfo? image;

  bool get hasStyleFacts =>
      localPadding != null ||
      flexSpacing != null ||
      textStyle != null ||
      decoration != null ||
      image != null;

  _ExtractedFacts withDecoration(CockpitStyleDecorationInfo? value) =>
      _ExtractedFacts(
        localPadding: localPadding,
        flexSpacing: flexSpacing,
        textStyle: textStyle,
        decoration: value,
        image: image,
      );
}

_PendingMeta _mergeMeta(_PendingMeta current, Widget widget) {
  final key = current.key ?? _stableKeyValue(widget.key);
  String? testId = current.testId;
  String? role = current.role;
  if (widget is Semantics) {
    testId ??= _nonEmpty(widget.properties.identifier);
    role ??= _inferRole(widget.properties);
  }
  final widgetType =
      current.widgetType ??
      ((widget is Text ||
              widget is RichText ||
              widget is Image ||
              widget is Container ||
              widget is Card ||
              widget is ElevatedButton ||
              widget is TextButton ||
              widget is OutlinedButton ||
              widget is IconButton ||
              widget.key != null)
          ? widget.runtimeType.toString()
          : null);
  return _PendingMeta(
    widgetType: widgetType,
    testId: testId,
    key: key,
    role: role,
  );
}

String? _inferRole(SemanticsProperties props) {
  if (props.button == true) return 'button';
  if (props.textField == true) return 'textField';
  if (props.link == true) return 'link';
  if (props.header == true) return 'header';
  if (props.image == true) return 'image';
  if (props.slider == true) return 'slider';
  if (props.checked != null) return 'checkbox';
  if (props.toggled != null) return 'switch';
  return null;
}

bool _isObscuredTextWidget(Widget widget) =>
    (widget is EditableText && widget.obscureText) ||
    (widget is TextField && widget.obscureText) ||
    (widget is CupertinoTextField && widget.obscureText);

Matrix4? _advanceTransform(
  RenderObject? parent,
  RenderObject child,
  Matrix4 parentTransform,
) {
  if (parent == null) return parentTransform;
  if (identical(child.parent, parent)) {
    final next = parentTransform.clone();
    parent.applyPaintTransform(child, next);
    return next;
  }
  final chain = <RenderObject>[];
  RenderObject? current = child;
  while (current != null && !identical(current, parent)) {
    chain.add(current);
    current = current.parent;
  }
  if (!identical(current, parent)) {
    // Disconnected overlay/portal subtree; reset transform origin.
    return Matrix4.identity();
  }
  final next = parentTransform.clone();
  RenderObject stepParent = parent;
  for (var i = chain.length - 1; i >= 0; i -= 1) {
    final stepChild = chain[i];
    stepParent.applyPaintTransform(stepChild, next);
    stepParent = stepChild;
  }
  return next;
}

Rect? _computeBounds(RenderObject ro, Matrix4 transform) {
  if (ro is! RenderBox || !ro.hasSize) return null;
  final rect = MatrixUtils.transformRect(transform, Offset.zero & ro.size);
  if (!rect.left.isFinite ||
      !rect.top.isFinite ||
      !rect.width.isFinite ||
      !rect.height.isFinite) {
    return null;
  }
  return rect;
}

bool _clipsChildrenToBounds(RenderObject ro) {
  if (ro is RenderClipRect) {
    return ro.clipper == null && ro.clipBehavior != Clip.none;
  }
  if (ro is RenderClipRRect) {
    return ro.clipper == null && ro.clipBehavior != Clip.none;
  }
  if (ro is RenderClipOval) {
    return ro.clipper == null && ro.clipBehavior != Clip.none;
  }
  if (ro is RenderPhysicalModel) return ro.clipBehavior != Clip.none;
  if (ro is RenderPhysicalShape) return ro.clipBehavior != Clip.none;
  if (ro is RenderStack) return ro.clipBehavior != Clip.none;
  if (ro is RenderViewportBase) return ro.clipBehavior != Clip.none;
  return false;
}

double? _readOpacity(RenderObject ro) {
  if (ro is RenderOpacity) return ro.opacity;
  if (ro is RenderAnimatedOpacity) return ro.opacity.value;
  return null;
}

_ExtractedFacts _extractFacts(
  RenderObject ro, {
  required double? localOpacity,
  required bool obscured,
}) {
  CockpitStyleEdgeInsets? localPadding;
  double? flexSpacing;
  CockpitStyleTextInfo? textStyle;
  CockpitStyleDecorationInfo? decoration;
  CockpitStyleImageInfo? image;

  if (ro is RenderPadding) {
    final resolved = ro.padding.resolve(ro.textDirection);
    localPadding = CockpitStyleEdgeInsets(
      top: resolved.top,
      right: resolved.right,
      bottom: resolved.bottom,
      left: resolved.left,
    );
  }
  if (ro is RenderFlex) {
    flexSpacing = ro.spacing;
  }
  if (ro is RenderParagraph) {
    textStyle = _extractTextInfo(ro, obscured: obscured);
  } else if (ro is RenderEditable) {
    textStyle = _extractEditableTextInfo(ro, obscured: obscured);
  }
  if (ro is RenderDecoratedBox) {
    decoration = _extractDecoration(
      ro.decoration,
      textDirection: ro.configuration.textDirection,
      opacity: localOpacity,
    );
  } else if (ro is RenderPhysicalModel) {
    final info = CockpitStyleDecorationInfo(
      backgroundColor: _formatColor(ro.color),
      borderRadius: _formatBorderRadius(ro.borderRadius),
      boxShadow: ro.elevation > 0 ? 'elevation:${_fmtNum(ro.elevation)}' : null,
      opacity: localOpacity,
    );
    if (!info.isEmpty) decoration = info;
  } else if (ro is RenderPhysicalShape) {
    final shape = ro.clipper is ShapeBorderClipper
        ? (ro.clipper! as ShapeBorderClipper).shape
        : null;
    final info = CockpitStyleDecorationInfo(
      backgroundColor: _formatColor(ro.color),
      border: _formatShapeBorder(shape),
      borderRadius: shape is RoundedRectangleBorder
          ? _formatBorderRadius(shape.borderRadius)
          : null,
      boxShadow: ro.elevation > 0 ? 'elevation:${_fmtNum(ro.elevation)}' : null,
      opacity: localOpacity,
    );
    if (!info.isEmpty) decoration = info;
  } else if (ro is RenderClipRRect) {
    final radius = _formatBorderRadius(
      ro.borderRadius,
      textDirection: ro.textDirection,
    );
    if (radius != null || localOpacity != null) {
      decoration = CockpitStyleDecorationInfo(
        borderRadius: radius,
        opacity: localOpacity,
      );
    }
  } else if (localOpacity != null) {
    decoration = CockpitStyleDecorationInfo(opacity: localOpacity);
  }

  if (ro is RenderImage) {
    image = CockpitStyleImageInfo(
      logicalWidth: ro.hasSize ? ro.size.width : 0,
      logicalHeight: ro.hasSize ? ro.size.height : 0,
      intrinsicWidth: ro.image?.width,
      intrinsicHeight: ro.image?.height,
      fit: ro.fit?.name,
    );
  }

  return _ExtractedFacts(
    localPadding: localPadding,
    flexSpacing: flexSpacing,
    textStyle: textStyle,
    decoration: decoration,
    image: image,
  );
}

CockpitStyleTextInfo _extractTextInfo(
  RenderParagraph ro, {
  required bool obscured,
}) {
  final style = ro.text.style ?? _firstChildTextStyle(ro.text);
  final rawPreview = obscured
      ? CockpitNetworkRedactor.masked
      : _truncatePreview(
          CockpitStyleInspector._redactor.text(ro.text.toPlainText()),
        );
  return CockpitStyleTextInfo(
    textPreview: rawPreview,
    fontFamily: style?.fontFamily,
    fontSize: style?.fontSize,
    fontWeight: style?.fontWeight?.value,
    height: style?.height,
    letterSpacing: style?.letterSpacing,
    color: _formatColor(style?.color),
    maxLines: ro.maxLines,
    overflow: ro.overflow.name,
    didExceedMaxLines: ro.hasSize ? ro.didExceedMaxLines : null,
  );
}

CockpitStyleTextInfo _extractEditableTextInfo(
  RenderEditable ro, {
  required bool obscured,
}) {
  final span = ro.text;
  final style = span == null
      ? null
      : (span.style ?? _firstChildTextStyle(span));
  final isObscured = obscured || ro.obscureText;
  final rawPreview = isObscured
      ? CockpitNetworkRedactor.masked
      : _truncatePreview(CockpitStyleInspector._redactor.text(ro.plainText));
  return CockpitStyleTextInfo(
    textPreview: rawPreview,
    fontFamily: style?.fontFamily,
    fontSize: style?.fontSize,
    fontWeight: style?.fontWeight?.value,
    height: style?.height,
    letterSpacing: style?.letterSpacing,
    color: _formatColor(style?.color),
    maxLines: ro.maxLines != null && ro.maxLines! > 0 ? ro.maxLines : null,
  );
}

TextStyle? _firstChildTextStyle(InlineSpan span) {
  if (span is TextSpan) {
    if (span.style != null) return span.style;
    final children = span.children;
    if (children != null) {
      for (final child in children) {
        final found = _firstChildTextStyle(child);
        if (found != null) return found;
      }
    }
  }
  return null;
}

CockpitStyleDecorationInfo? _extractDecoration(
  Decoration raw, {
  required TextDirection? textDirection,
  required double? opacity,
}) {
  CockpitStyleDecorationInfo info;
  if (raw is BoxDecoration) {
    final gradientType = switch (raw.gradient) {
      LinearGradient() => 'linear',
      RadialGradient() => 'radial',
      SweepGradient() => 'sweep',
      final Gradient g => g.runtimeType.toString(),
      null => null,
    };
    info = CockpitStyleDecorationInfo(
      backgroundColor: _formatColor(raw.color),
      gradientType: gradientType,
      border: _formatBoxBorder(raw.border, textDirection: textDirection),
      borderRadius: _formatBorderRadius(
        raw.borderRadius,
        textDirection: textDirection,
      ),
      boxShadow: _formatBoxShadows(raw.boxShadow),
      opacity: opacity,
    );
  } else if (raw is ShapeDecoration) {
    final gradientType = switch (raw.gradient) {
      LinearGradient() => 'linear',
      RadialGradient() => 'radial',
      SweepGradient() => 'sweep',
      final Gradient g => g.runtimeType.toString(),
      null => null,
    };
    info = CockpitStyleDecorationInfo(
      backgroundColor: _formatColor(raw.color),
      gradientType: gradientType,
      border: _formatShapeBorder(raw.shape),
      borderRadius: raw.shape is RoundedRectangleBorder
          ? _formatBorderRadius(
              (raw.shape as RoundedRectangleBorder).borderRadius,
              textDirection: textDirection,
            )
          : null,
      boxShadow: _formatBoxShadows(raw.shadows),
      opacity: opacity,
    );
  } else {
    info = CockpitStyleDecorationInfo(opacity: opacity);
  }
  return info.isEmpty ? null : info;
}

CockpitStyleDecorationInfo _mergeDecoration(
  CockpitStyleDecorationInfo? base,
  CockpitStyleDecorationInfo overlay,
) {
  if (base == null) return overlay;
  final mergedOpacity = base.opacity == null
      ? overlay.opacity
      : overlay.opacity == null
      ? base.opacity
      : base.opacity! * overlay.opacity!;
  return CockpitStyleDecorationInfo(
    backgroundColor: base.backgroundColor ?? overlay.backgroundColor,
    gradientType: base.gradientType ?? overlay.gradientType,
    border: base.border ?? overlay.border,
    borderRadius: base.borderRadius ?? overlay.borderRadius,
    boxShadow: base.boxShadow ?? overlay.boxShadow,
    opacity: mergedOpacity,
  );
}

String? _formatColor(Color? color) {
  if (color == null) return null;
  return '#${color.toARGB32().toRadixString(16).padLeft(8, '0').toUpperCase()}';
}

String? _formatBoxBorder(
  BoxBorder? border, {
  required TextDirection? textDirection,
}) {
  if (border == null) return null;
  if (border is Border) {
    final t = border.top;
    final r = border.right;
    final b = border.bottom;
    final l = border.left;
    if (t.style == BorderStyle.none &&
        r.style == BorderStyle.none &&
        b.style == BorderStyle.none &&
        l.style == BorderStyle.none) {
      return null;
    }
    if (t == r && r == b && b == l) return _formatBorderSide(t);
    return 't:${_formatBorderSide(t)},r:${_formatBorderSide(r)},'
        'b:${_formatBorderSide(b)},l:${_formatBorderSide(l)}';
  }
  return border.runtimeType.toString();
}

String? _formatShapeBorder(ShapeBorder? shape) {
  if (shape is OutlinedBorder && shape.side.style != BorderStyle.none) {
    return _formatBorderSide(shape.side);
  }
  return null;
}

String _formatBorderSide(BorderSide side) => side.style == BorderStyle.none
    ? 'none'
    : '${_fmtNum(side.width)} ${_formatColor(side.color)}';

String? _formatBorderRadius(
  BorderRadiusGeometry? geometry, {
  TextDirection? textDirection,
}) {
  if (geometry == null) return null;
  final resolved = geometry.resolve(textDirection ?? TextDirection.ltr);
  if (resolved == BorderRadius.zero) return null;
  final tl = resolved.topLeft;
  final tr = resolved.topRight;
  final br = resolved.bottomRight;
  final bl = resolved.bottomLeft;
  if (tl == tr && tr == br && br == bl) {
    return _formatRadius(tl);
  }
  return '${_formatRadius(tl)},${_formatRadius(tr)},'
      '${_formatRadius(br)},${_formatRadius(bl)}';
}

String _formatRadius(Radius radius) => radius.x == radius.y
    ? _fmtNum(radius.x)
    : '${_fmtNum(radius.x)}/${_fmtNum(radius.y)}';

String? _formatBoxShadows(List<BoxShadow>? shadows) {
  if (shadows == null || shadows.isEmpty) return null;
  return shadows
      .map(
        (shadow) =>
            '${_fmtNum(shadow.offset.dx)},${_fmtNum(shadow.offset.dy)} '
            'blur:${_fmtNum(shadow.blurRadius)} '
            'spread:${_fmtNum(shadow.spreadRadius)} '
            '${_formatColor(shadow.color)}',
      )
      .join('; ');
}

String _fmtNum(double value) {
  final rounded = (value * 100).round() / 100;
  return rounded == rounded.truncateToDouble()
      ? rounded.toInt().toString()
      : rounded.toString();
}

CockpitStyleRect _toStyleRect(Rect rect) => CockpitStyleRect(
  x: rect.left,
  y: rect.top,
  width: rect.width,
  height: rect.height,
);

String _truncatePreview(String value) {
  if (value.length <= cockpitStyleMaxTextPreviewLength) return value;
  var end = cockpitStyleMaxTextPreviewLength;
  // Avoid splitting a UTF-16 surrogate pair at the boundary.
  if (end > 0 && (value.codeUnitAt(end - 1) & 0xFC00) == 0xD800) {
    end -= 1;
  }
  return value.substring(0, end);
}

String? _stableKeyValue(Key? key) {
  final value = switch (key) {
    ValueKey<Object?>(value: final v) => v,
    ObjectKey(value: final v) => v,
    _ => null,
  };
  if (value == null || value.runtimeType.toString().startsWith('_')) {
    return null;
  }
  return _nonEmpty(value.toString());
}

String? _nonEmpty(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}
