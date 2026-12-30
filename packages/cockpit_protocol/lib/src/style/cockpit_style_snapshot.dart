import 'package:collection/collection.dart';

import '../test/cockpit_test_value_reader.dart';

/// Maximum UTF-16 code-unit length permitted for redacted text previews.
const int cockpitStyleMaxTextPreviewLength = 256;

final RegExp _argbHexPattern = RegExp(r'^#[0-9A-Fa-f]{8}$');

final class CockpitStyleRect {
  CockpitStyleRect({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  }) {
    _requireFinite(x, 'x');
    _requireFinite(y, 'y');
    _requireFinite(width, 'width');
    _requireFinite(height, 'height');
  }

  final double x;
  final double y;
  final double width;
  final double height;

  Map<String, Object?> toJson() => <String, Object?>{
    'x': x,
    'y': y,
    'width': width,
    'height': height,
  };

  factory CockpitStyleRect.fromJson(Object? value, {String path = r'$'}) {
    final json = CockpitTestValueReader.object(value, path);
    const fields = <String>{'x', 'y', 'width', 'height'};
    CockpitTestValueReader.keys(json, fields, path, required: fields);
    return CockpitStyleRect(
      x: CockpitTestValueReader.number(json['x'], '$path.x'),
      y: CockpitTestValueReader.number(json['y'], '$path.y'),
      width: CockpitTestValueReader.number(json['width'], '$path.width'),
      height: CockpitTestValueReader.number(json['height'], '$path.height'),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CockpitStyleRect &&
          other.x == x &&
          other.y == y &&
          other.width == width &&
          other.height == height;

  @override
  int get hashCode => Object.hash(x, y, width, height);
}

final class CockpitStyleEdgeInsets {
  CockpitStyleEdgeInsets({
    required this.top,
    required this.right,
    required this.bottom,
    required this.left,
  }) {
    _requireFinite(top, 'top');
    _requireFinite(right, 'right');
    _requireFinite(bottom, 'bottom');
    _requireFinite(left, 'left');
  }

  final double top;
  final double right;
  final double bottom;
  final double left;

  Map<String, Object?> toJson() => <String, Object?>{
    'top': top,
    'right': right,
    'bottom': bottom,
    'left': left,
  };

  factory CockpitStyleEdgeInsets.fromJson(Object? value, {String path = r'$'}) {
    final json = CockpitTestValueReader.object(value, path);
    const fields = <String>{'top', 'right', 'bottom', 'left'};
    CockpitTestValueReader.keys(json, fields, path, required: fields);
    return CockpitStyleEdgeInsets(
      top: CockpitTestValueReader.number(json['top'], '$path.top'),
      right: CockpitTestValueReader.number(json['right'], '$path.right'),
      bottom: CockpitTestValueReader.number(json['bottom'], '$path.bottom'),
      left: CockpitTestValueReader.number(json['left'], '$path.left'),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CockpitStyleEdgeInsets &&
          other.top == top &&
          other.right == right &&
          other.bottom == bottom &&
          other.left == left;

  @override
  int get hashCode => Object.hash(top, right, bottom, left);
}

final class CockpitStyleTextInfo {
  CockpitStyleTextInfo({
    this.textPreview,
    this.fontFamily,
    this.fontSize,
    this.fontWeight,
    this.height,
    this.letterSpacing,
    this.color,
    this.maxLines,
    this.overflow,
    this.didExceedMaxLines,
  }) {
    if (textPreview != null &&
        textPreview!.length > cockpitStyleMaxTextPreviewLength) {
      throw FormatException(
        'textPreview exceeds $cockpitStyleMaxTextPreviewLength characters.',
      );
    }
    if (fontSize != null) _requireFinite(fontSize!, 'fontSize');
    if (height != null) _requireFinite(height!, 'height');
    if (letterSpacing != null) _requireFinite(letterSpacing!, 'letterSpacing');
    if (color != null && !_argbHexPattern.hasMatch(color!)) {
      throw FormatException('Expected #AARRGGBB color, got "$color".');
    }
    if (maxLines != null && maxLines! < 1) {
      throw const FormatException('maxLines must be at least 1.');
    }
  }

  final String? textPreview;
  final String? fontFamily;
  final double? fontSize;
  final int? fontWeight;
  final double? height;
  final double? letterSpacing;
  final String? color;
  final int? maxLines;
  final String? overflow;
  final bool? didExceedMaxLines;

  Map<String, Object?> toJson() => <String, Object?>{
    if (textPreview != null) 'textPreview': textPreview,
    if (fontFamily != null) 'fontFamily': fontFamily,
    if (fontSize != null) 'fontSize': fontSize,
    if (fontWeight != null) 'fontWeight': fontWeight,
    if (height != null) 'height': height,
    if (letterSpacing != null) 'letterSpacing': letterSpacing,
    if (color != null) 'color': color,
    if (maxLines != null) 'maxLines': maxLines,
    if (overflow != null) 'overflow': overflow,
    if (didExceedMaxLines != null) 'didExceedMaxLines': didExceedMaxLines,
  };

  factory CockpitStyleTextInfo.fromJson(Object? value, {String path = r'$'}) {
    final json = CockpitTestValueReader.object(value, path);
    CockpitTestValueReader.keys(json, const <String>{
      'textPreview',
      'fontFamily',
      'fontSize',
      'fontWeight',
      'height',
      'letterSpacing',
      'color',
      'maxLines',
      'overflow',
      'didExceedMaxLines',
    }, path);
    return CockpitStyleTextInfo(
      textPreview: _optionalText(json['textPreview'], '$path.textPreview'),
      fontFamily: CockpitTestValueReader.optionalString(
        json['fontFamily'],
        '$path.fontFamily',
      ),
      fontSize: json['fontSize'] == null
          ? null
          : CockpitTestValueReader.number(json['fontSize'], '$path.fontSize'),
      fontWeight: json['fontWeight'] == null
          ? null
          : CockpitTestValueReader.integer(
              json['fontWeight'],
              '$path.fontWeight',
              minimum: 1,
              maximum: 1000,
            ),
      height: json['height'] == null
          ? null
          : CockpitTestValueReader.number(json['height'], '$path.height'),
      letterSpacing: json['letterSpacing'] == null
          ? null
          : CockpitTestValueReader.number(
              json['letterSpacing'],
              '$path.letterSpacing',
            ),
      color: CockpitTestValueReader.optionalString(
        json['color'],
        '$path.color',
      ),
      maxLines: json['maxLines'] == null
          ? null
          : CockpitTestValueReader.integer(
              json['maxLines'],
              '$path.maxLines',
              minimum: 1,
            ),
      overflow: CockpitTestValueReader.optionalString(
        json['overflow'],
        '$path.overflow',
      ),
      didExceedMaxLines: json['didExceedMaxLines'] == null
          ? null
          : CockpitTestValueReader.boolean(
              json['didExceedMaxLines'],
              '$path.didExceedMaxLines',
            ),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CockpitStyleTextInfo &&
          other.textPreview == textPreview &&
          other.fontFamily == fontFamily &&
          other.fontSize == fontSize &&
          other.fontWeight == fontWeight &&
          other.height == height &&
          other.letterSpacing == letterSpacing &&
          other.color == color &&
          other.maxLines == maxLines &&
          other.overflow == overflow &&
          other.didExceedMaxLines == didExceedMaxLines;

  @override
  int get hashCode => Object.hash(
    textPreview,
    fontFamily,
    fontSize,
    fontWeight,
    height,
    letterSpacing,
    color,
    maxLines,
    overflow,
    didExceedMaxLines,
  );
}

final class CockpitStyleDecorationInfo {
  CockpitStyleDecorationInfo({
    this.backgroundColor,
    this.gradientType,
    this.border,
    this.borderRadius,
    this.boxShadow,
    this.opacity,
  }) {
    if (backgroundColor != null &&
        !_argbHexPattern.hasMatch(backgroundColor!)) {
      throw FormatException(
        'Expected #AARRGGBB backgroundColor, got "$backgroundColor".',
      );
    }
    if (opacity != null) {
      _requireFinite(opacity!, 'opacity');
      if (opacity! < 0 || opacity! > 1) {
        throw const FormatException('opacity must be between 0 and 1.');
      }
    }
  }

  final String? backgroundColor;
  final String? gradientType;
  final String? border;
  final String? borderRadius;
  final String? boxShadow;
  final double? opacity;

  bool get isEmpty =>
      backgroundColor == null &&
      gradientType == null &&
      border == null &&
      borderRadius == null &&
      boxShadow == null &&
      opacity == null;

  Map<String, Object?> toJson() => <String, Object?>{
    if (backgroundColor != null) 'backgroundColor': backgroundColor,
    if (gradientType != null) 'gradientType': gradientType,
    if (border != null) 'border': border,
    if (borderRadius != null) 'borderRadius': borderRadius,
    if (boxShadow != null) 'boxShadow': boxShadow,
    if (opacity != null) 'opacity': opacity,
  };

  factory CockpitStyleDecorationInfo.fromJson(
    Object? value, {
    String path = r'$',
  }) {
    final json = CockpitTestValueReader.object(value, path);
    CockpitTestValueReader.keys(json, const <String>{
      'backgroundColor',
      'gradientType',
      'border',
      'borderRadius',
      'boxShadow',
      'opacity',
    }, path);
    return CockpitStyleDecorationInfo(
      backgroundColor: CockpitTestValueReader.optionalString(
        json['backgroundColor'],
        '$path.backgroundColor',
      ),
      gradientType: CockpitTestValueReader.optionalString(
        json['gradientType'],
        '$path.gradientType',
      ),
      border: CockpitTestValueReader.optionalString(
        json['border'],
        '$path.border',
      ),
      borderRadius: CockpitTestValueReader.optionalString(
        json['borderRadius'],
        '$path.borderRadius',
      ),
      boxShadow: CockpitTestValueReader.optionalString(
        json['boxShadow'],
        '$path.boxShadow',
      ),
      opacity: json['opacity'] == null
          ? null
          : CockpitTestValueReader.number(json['opacity'], '$path.opacity'),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CockpitStyleDecorationInfo &&
          other.backgroundColor == backgroundColor &&
          other.gradientType == gradientType &&
          other.border == border &&
          other.borderRadius == borderRadius &&
          other.boxShadow == boxShadow &&
          other.opacity == opacity;

  @override
  int get hashCode => Object.hash(
    backgroundColor,
    gradientType,
    border,
    borderRadius,
    boxShadow,
    opacity,
  );
}

final class CockpitStyleImageInfo {
  CockpitStyleImageInfo({
    required this.logicalWidth,
    required this.logicalHeight,
    this.intrinsicWidth,
    this.intrinsicHeight,
    this.fit,
  }) {
    _requireFinite(logicalWidth, 'logicalWidth');
    _requireFinite(logicalHeight, 'logicalHeight');
    if (intrinsicWidth != null && intrinsicWidth! < 0) {
      throw const FormatException('intrinsicWidth cannot be negative.');
    }
    if (intrinsicHeight != null && intrinsicHeight! < 0) {
      throw const FormatException('intrinsicHeight cannot be negative.');
    }
  }

  final double logicalWidth;
  final double logicalHeight;
  final int? intrinsicWidth;
  final int? intrinsicHeight;
  final String? fit;

  Map<String, Object?> toJson() => <String, Object?>{
    'logicalWidth': logicalWidth,
    'logicalHeight': logicalHeight,
    if (intrinsicWidth != null) 'intrinsicWidth': intrinsicWidth,
    if (intrinsicHeight != null) 'intrinsicHeight': intrinsicHeight,
    if (fit != null) 'fit': fit,
  };

  factory CockpitStyleImageInfo.fromJson(Object? value, {String path = r'$'}) {
    final json = CockpitTestValueReader.object(value, path);
    CockpitTestValueReader.keys(
      json,
      const <String>{
        'logicalWidth',
        'logicalHeight',
        'intrinsicWidth',
        'intrinsicHeight',
        'fit',
      },
      path,
      required: const <String>{'logicalWidth', 'logicalHeight'},
    );
    return CockpitStyleImageInfo(
      logicalWidth: CockpitTestValueReader.number(
        json['logicalWidth'],
        '$path.logicalWidth',
      ),
      logicalHeight: CockpitTestValueReader.number(
        json['logicalHeight'],
        '$path.logicalHeight',
      ),
      intrinsicWidth: json['intrinsicWidth'] == null
          ? null
          : CockpitTestValueReader.integer(
              json['intrinsicWidth'],
              '$path.intrinsicWidth',
              minimum: 0,
            ),
      intrinsicHeight: json['intrinsicHeight'] == null
          ? null
          : CockpitTestValueReader.integer(
              json['intrinsicHeight'],
              '$path.intrinsicHeight',
              minimum: 0,
            ),
      fit: CockpitTestValueReader.optionalString(json['fit'], '$path.fit'),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CockpitStyleImageInfo &&
          other.logicalWidth == logicalWidth &&
          other.logicalHeight == logicalHeight &&
          other.intrinsicWidth == intrinsicWidth &&
          other.intrinsicHeight == intrinsicHeight &&
          other.fit == fit;

  @override
  int get hashCode => Object.hash(
    logicalWidth,
    logicalHeight,
    intrinsicWidth,
    intrinsicHeight,
    fit,
  );
}

final class CockpitStyleNode {
  CockpitStyleNode({
    required this.id,
    required this.widgetType,
    this.testId,
    this.key,
    this.role,
    required this.rect,
    this.localPadding,
    this.flexSpacing,
    this.textStyle,
    this.decoration,
    this.image,
    List<CockpitStyleNode> children = const <CockpitStyleNode>[],
  }) : children = List<CockpitStyleNode>.unmodifiable(children) {
    if (flexSpacing != null) _requireFinite(flexSpacing!, 'flexSpacing');
  }

  final String id;
  final String widgetType;
  final String? testId;
  final String? key;
  final String? role;
  final CockpitStyleRect rect;
  final CockpitStyleEdgeInsets? localPadding;
  final double? flexSpacing;
  final CockpitStyleTextInfo? textStyle;
  final CockpitStyleDecorationInfo? decoration;
  final CockpitStyleImageInfo? image;
  final List<CockpitStyleNode> children;

  static const ListEquality<CockpitStyleNode> _childEquality =
      ListEquality<CockpitStyleNode>();

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'widgetType': widgetType,
    if (testId != null) 'testId': testId,
    if (key != null) 'key': key,
    if (role != null) 'role': role,
    'rect': rect.toJson(),
    if (localPadding != null) 'localPadding': localPadding!.toJson(),
    if (flexSpacing != null) 'flexSpacing': flexSpacing,
    if (textStyle != null) 'textStyle': textStyle!.toJson(),
    if (decoration != null) 'decoration': decoration!.toJson(),
    if (image != null) 'image': image!.toJson(),
    if (children.isNotEmpty)
      'children': children.map((child) => child.toJson()).toList(),
  };

  factory CockpitStyleNode.fromJson(Object? value, {String path = r'$'}) {
    final json = CockpitTestValueReader.object(value, path);
    CockpitTestValueReader.keys(
      json,
      const <String>{
        'id',
        'widgetType',
        'testId',
        'key',
        'role',
        'rect',
        'localPadding',
        'flexSpacing',
        'textStyle',
        'decoration',
        'image',
        'children',
      },
      path,
      required: const <String>{'id', 'widgetType', 'rect'},
    );
    final rawChildren = json['children'] == null
        ? const <Object?>[]
        : CockpitTestValueReader.list(json['children'], '$path.children');
    return CockpitStyleNode(
      id: CockpitTestValueReader.string(json['id'], '$path.id'),
      widgetType: CockpitTestValueReader.string(
        json['widgetType'],
        '$path.widgetType',
      ),
      testId: CockpitTestValueReader.optionalString(
        json['testId'],
        '$path.testId',
      ),
      key: CockpitTestValueReader.optionalString(json['key'], '$path.key'),
      role: CockpitTestValueReader.optionalString(json['role'], '$path.role'),
      rect: CockpitStyleRect.fromJson(json['rect'], path: '$path.rect'),
      localPadding: json['localPadding'] == null
          ? null
          : CockpitStyleEdgeInsets.fromJson(
              json['localPadding'],
              path: '$path.localPadding',
            ),
      flexSpacing: json['flexSpacing'] == null
          ? null
          : CockpitTestValueReader.number(
              json['flexSpacing'],
              '$path.flexSpacing',
            ),
      textStyle: json['textStyle'] == null
          ? null
          : CockpitStyleTextInfo.fromJson(
              json['textStyle'],
              path: '$path.textStyle',
            ),
      decoration: json['decoration'] == null
          ? null
          : CockpitStyleDecorationInfo.fromJson(
              json['decoration'],
              path: '$path.decoration',
            ),
      image: json['image'] == null
          ? null
          : CockpitStyleImageInfo.fromJson(json['image'], path: '$path.image'),
      children: <CockpitStyleNode>[
        for (var index = 0; index < rawChildren.length; index += 1)
          CockpitStyleNode.fromJson(
            rawChildren[index],
            path: '$path.children[$index]',
          ),
      ],
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CockpitStyleNode &&
          other.id == id &&
          other.widgetType == widgetType &&
          other.testId == testId &&
          other.key == key &&
          other.role == role &&
          other.rect == rect &&
          other.localPadding == localPadding &&
          other.flexSpacing == flexSpacing &&
          other.textStyle == textStyle &&
          other.decoration == decoration &&
          other.image == image &&
          _childEquality.equals(other.children, children);

  @override
  int get hashCode => Object.hash(
    id,
    widgetType,
    testId,
    key,
    role,
    rect,
    localPadding,
    flexSpacing,
    textStyle,
    decoration,
    image,
    _childEquality.hash(children),
  );
}

final class CockpitStyleSnapshot {
  CockpitStyleSnapshot({
    required this.viewportWidth,
    required this.viewportHeight,
    required this.devicePixelRatio,
    required this.totalVisited,
    required this.truncated,
    List<CockpitStyleNode> nodes = const <CockpitStyleNode>[],
  }) : nodes = List<CockpitStyleNode>.unmodifiable(nodes) {
    _requireFinite(viewportWidth, 'viewportWidth');
    _requireFinite(viewportHeight, 'viewportHeight');
    _requireFinite(devicePixelRatio, 'devicePixelRatio');
    if (viewportWidth < 0 || viewportHeight < 0 || devicePixelRatio <= 0) {
      throw const FormatException('Invalid viewport metrics.');
    }
    if (totalVisited < 0) {
      throw const FormatException('totalVisited cannot be negative.');
    }
  }

  final double viewportWidth;
  final double viewportHeight;
  final double devicePixelRatio;
  final int totalVisited;
  final bool truncated;
  final List<CockpitStyleNode> nodes;

  static const ListEquality<CockpitStyleNode> _nodeEquality =
      ListEquality<CockpitStyleNode>();

  Map<String, Object?> toJson() => <String, Object?>{
    'viewportWidth': viewportWidth,
    'viewportHeight': viewportHeight,
    'devicePixelRatio': devicePixelRatio,
    'totalVisited': totalVisited,
    'truncated': truncated,
    'nodes': nodes.map((node) => node.toJson()).toList(),
  };

  factory CockpitStyleSnapshot.fromJson(Object? value, {String path = r'$'}) {
    final json = CockpitTestValueReader.object(value, path);
    const fields = <String>{
      'viewportWidth',
      'viewportHeight',
      'devicePixelRatio',
      'totalVisited',
      'truncated',
      'nodes',
    };
    CockpitTestValueReader.keys(json, fields, path, required: fields);
    final rawNodes = CockpitTestValueReader.list(json['nodes'], '$path.nodes');
    return CockpitStyleSnapshot(
      viewportWidth: CockpitTestValueReader.number(
        json['viewportWidth'],
        '$path.viewportWidth',
      ),
      viewportHeight: CockpitTestValueReader.number(
        json['viewportHeight'],
        '$path.viewportHeight',
      ),
      devicePixelRatio: CockpitTestValueReader.number(
        json['devicePixelRatio'],
        '$path.devicePixelRatio',
      ),
      totalVisited: CockpitTestValueReader.integer(
        json['totalVisited'],
        '$path.totalVisited',
        minimum: 0,
      ),
      truncated: CockpitTestValueReader.boolean(
        json['truncated'],
        '$path.truncated',
      ),
      nodes: <CockpitStyleNode>[
        for (var index = 0; index < rawNodes.length; index += 1)
          CockpitStyleNode.fromJson(
            rawNodes[index],
            path: '$path.nodes[$index]',
          ),
      ],
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CockpitStyleSnapshot &&
          other.viewportWidth == viewportWidth &&
          other.viewportHeight == viewportHeight &&
          other.devicePixelRatio == devicePixelRatio &&
          other.totalVisited == totalVisited &&
          other.truncated == truncated &&
          _nodeEquality.equals(other.nodes, nodes);

  @override
  int get hashCode => Object.hash(
    viewportWidth,
    viewportHeight,
    devicePixelRatio,
    totalVisited,
    truncated,
    _nodeEquality.hash(nodes),
  );
}

final class CockpitStyleMismatch {
  const CockpitStyleMismatch({
    required this.field,
    required this.expected,
    required this.actual,
  });

  final String field;
  final Object? expected;
  final Object? actual;

  Map<String, Object?> toJson() => <String, Object?>{
    'field': field,
    'expected': expected,
    'actual': actual,
  };
}

final class CockpitStyleAssertionResult {
  CockpitStyleAssertionResult({
    List<CockpitStyleMismatch> mismatches = const <CockpitStyleMismatch>[],
  }) : mismatches = List<CockpitStyleMismatch>.unmodifiable(mismatches);

  final List<CockpitStyleMismatch> mismatches;

  bool get matched => mismatches.isEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'matched': matched,
    'mismatches': mismatches.map((item) => item.toJson()).toList(),
  };
}

const Set<String> _textStyleFields = <String>{
  'fontFamily',
  'fontSize',
  'fontWeight',
  'letterSpacing',
  'color',
  'maxLines',
  'overflow',
  'didExceedMaxLines',
};

/// Evaluates declarative style expectations against a [CockpitStyleNode].
///
/// Numeric fields accept either a plain number (compared with [tolerance]) or
/// `{'value': num, 'tolerance': num}`.
///
/// Bare `height` targets `textStyle.height` when [expected] also contains a
/// text-style field and does not contain `width`; otherwise it targets
/// `rect.height`. Callers can always disambiguate via `textStyle.height` /
/// `lineHeight` or `rect.height`.
CockpitStyleAssertionResult evaluateCockpitStyleExpectation(
  CockpitStyleNode node,
  Map<String, Object?> expected, {
  double tolerance = 0,
}) {
  if (!tolerance.isFinite || tolerance < 0) {
    throw ArgumentError.value(
      tolerance,
      'tolerance',
      'Must be a finite non-negative number.',
    );
  }
  final hasTextKey = expected.keys.any(_textStyleFields.contains);
  final hasWidthKey = expected.containsKey('width');
  final mismatches = <CockpitStyleMismatch>[];

  for (final entry in expected.entries) {
    final field = entry.key;
    final want = entry.value;
    switch (field) {
      case 'fontFamily':
        _checkExact(mismatches, field, want, node.textStyle?.fontFamily);
      case 'fontSize':
        _checkNumber(
          mismatches,
          field,
          want,
          node.textStyle?.fontSize,
          tolerance,
        );
      case 'fontWeight':
        _checkNumber(
          mismatches,
          field,
          want,
          node.textStyle?.fontWeight?.toDouble(),
          tolerance,
        );
      case 'textStyle.height':
      case 'lineHeight':
        _checkNumber(
          mismatches,
          field,
          want,
          node.textStyle?.height,
          tolerance,
        );
      case 'rect.height':
        _checkNumber(mismatches, field, want, node.rect.height, tolerance);
      case 'height':
        final actual = hasTextKey && !hasWidthKey
            ? node.textStyle?.height
            : node.rect.height;
        _checkNumber(mismatches, field, want, actual, tolerance);
      case 'letterSpacing':
        _checkNumber(
          mismatches,
          field,
          want,
          node.textStyle?.letterSpacing,
          tolerance,
        );
      case 'color':
        _checkColor(mismatches, field, want, node.textStyle?.color);
      case 'maxLines':
        _checkNumber(
          mismatches,
          field,
          want,
          node.textStyle?.maxLines?.toDouble(),
          tolerance,
        );
      case 'overflow':
        _checkExact(mismatches, field, want, node.textStyle?.overflow);
      case 'didExceedMaxLines':
        _checkExact(mismatches, field, want, node.textStyle?.didExceedMaxLines);
      case 'backgroundColor':
        _checkColor(mismatches, field, want, node.decoration?.backgroundColor);
      case 'borderRadius':
        _checkBorderRadius(
          mismatches,
          field,
          want,
          node.decoration?.borderRadius,
          tolerance,
        );
      case 'opacity':
        _checkNumber(
          mismatches,
          field,
          want,
          node.decoration?.opacity,
          tolerance,
        );
      case 'localPadding':
        _checkPadding(mismatches, want, node.localPadding, tolerance);
      case 'flexSpacing':
        _checkNumber(mismatches, field, want, node.flexSpacing, tolerance);
      case 'width':
        _checkNumber(mismatches, field, want, node.rect.width, tolerance);
      case 'fit':
        _checkExact(mismatches, field, want, node.image?.fit);
      default:
        throw ArgumentError.value(
          field,
          'expected',
          'Unsupported style assertion field.',
        );
    }
  }
  return CockpitStyleAssertionResult(mismatches: mismatches);
}

void _checkExact(
  List<CockpitStyleMismatch> mismatches,
  String field,
  Object? expected,
  Object? actual,
) {
  if (expected != actual) {
    mismatches.add(
      CockpitStyleMismatch(field: field, expected: expected, actual: actual),
    );
  }
}

void _checkColor(
  List<CockpitStyleMismatch> mismatches,
  String field,
  Object? expected,
  String? actual,
) {
  if (expected is String && actual != null) {
    if (expected.trim().toUpperCase() == actual.trim().toUpperCase()) return;
  } else if (expected == actual) {
    return;
  }
  mismatches.add(
    CockpitStyleMismatch(field: field, expected: expected, actual: actual),
  );
}

void _checkNumber(
  List<CockpitStyleMismatch> mismatches,
  String field,
  Object? expected,
  double? actual,
  double defaultTolerance,
) {
  final spec = _parseNumericSpec(expected, defaultTolerance);
  if (spec == null) {
    if (expected != actual) {
      mismatches.add(
        CockpitStyleMismatch(field: field, expected: expected, actual: actual),
      );
    }
    return;
  }
  if (actual == null || (actual - spec.value).abs() > spec.tolerance) {
    mismatches.add(
      CockpitStyleMismatch(field: field, expected: expected, actual: actual),
    );
  }
}

void _checkBorderRadius(
  List<CockpitStyleMismatch> mismatches,
  String field,
  Object? expected,
  String? actual,
  double defaultTolerance,
) {
  final spec = _parseNumericSpec(expected, defaultTolerance);
  if (spec == null) {
    _checkExact(mismatches, field, expected, actual);
    return;
  }
  final parsedActual = actual == null ? null : double.tryParse(actual);
  if (parsedActual == null ||
      (parsedActual - spec.value).abs() > spec.tolerance) {
    mismatches.add(
      CockpitStyleMismatch(field: field, expected: expected, actual: actual),
    );
  }
}

void _checkPadding(
  List<CockpitStyleMismatch> mismatches,
  Object? expected,
  CockpitStyleEdgeInsets? actual,
  double defaultTolerance,
) {
  if (expected == null) {
    if (actual != null) {
      mismatches.add(
        CockpitStyleMismatch(
          field: 'localPadding',
          expected: null,
          actual: actual.toJson(),
        ),
      );
    }
    return;
  }
  final uniform = _parseNumericSpec(expected, defaultTolerance);
  if (uniform != null) {
    if (actual == null) {
      mismatches.add(
        CockpitStyleMismatch(
          field: 'localPadding',
          expected: expected,
          actual: null,
        ),
      );
      return;
    }
    for (final side in <(String, double)>[
      ('top', actual.top),
      ('right', actual.right),
      ('bottom', actual.bottom),
      ('left', actual.left),
    ]) {
      if ((side.$2 - uniform.value).abs() > uniform.tolerance) {
        mismatches.add(
          CockpitStyleMismatch(
            field: 'localPadding.${side.$1}',
            expected: expected,
            actual: side.$2,
          ),
        );
      }
    }
    return;
  }
  if (expected is! Map<Object?, Object?>) {
    throw ArgumentError.value(
      expected,
      'localPadding',
      'Expected a number or edge-insets map.',
    );
  }
  final mapTolerance = expected['tolerance'] is num
      ? (expected['tolerance']! as num).toDouble()
      : defaultTolerance;
  if (!mapTolerance.isFinite || mapTolerance < 0) {
    throw ArgumentError.value(
      mapTolerance,
      'localPadding.tolerance',
      'Must be a finite non-negative number.',
    );
  }
  for (final entry in expected.entries) {
    final side = entry.key;
    if (side == 'tolerance') continue;
    final actualSide = switch (side) {
      'top' => actual?.top,
      'right' => actual?.right,
      'bottom' => actual?.bottom,
      'left' => actual?.left,
      _ => throw ArgumentError.value(
        side,
        'localPadding',
        'Unsupported padding field.',
      ),
    };
    _checkNumber(
      mismatches,
      'localPadding.$side',
      entry.value,
      actualSide,
      mapTolerance,
    );
  }
}

({double value, double tolerance})? _parseNumericSpec(
  Object? raw,
  double defaultTolerance,
) {
  if (raw is num && raw.isFinite) {
    return (value: raw.toDouble(), tolerance: defaultTolerance);
  }
  if (raw is Map<Object?, Object?> && raw.containsKey('value')) {
    final value = raw['value'];
    final tol = raw['tolerance'] ?? defaultTolerance;
    if (value is num &&
        value.isFinite &&
        tol is num &&
        tol.isFinite &&
        tol >= 0) {
      return (value: value.toDouble(), tolerance: tol.toDouble());
    }
    throw ArgumentError.value(
      raw,
      'expected',
      'Invalid numeric tolerance spec.',
    );
  }
  return null;
}

String? _optionalText(Object? value, String path) {
  if (value == null) return null;
  if (value is! String) {
    throw FormatException('Expected a string at $path.');
  }
  if (value.length > cockpitStyleMaxTextPreviewLength) {
    throw FormatException(
      'Expected $path to be at most $cockpitStyleMaxTextPreviewLength characters.',
    );
  }
  return value;
}

void _requireFinite(double value, String field) {
  if (!value.isFinite) {
    throw FormatException('$field must be finite.');
  }
}
