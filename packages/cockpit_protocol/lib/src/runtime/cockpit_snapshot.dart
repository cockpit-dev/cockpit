import 'package:collection/collection.dart';

import '../control/cockpit_command_type.dart';
import '../foundation/cockpit_json_read.dart';
import '../model/cockpit_artifact_ref.dart';
import '../network/cockpit_network_snapshot.dart';
import 'cockpit_accessibility_summary.dart';
import 'cockpit_control_state.dart';
import 'cockpit_rebuild_models.dart';
import 'cockpit_snapshot_options.dart';
import 'cockpit_runtime_snapshot.dart';
import 'cockpit_widget_tree.dart';

enum CockpitDiagnosticCategory {
  basic('basic'),
  layout('layout'),
  spacing('spacing'),
  appearance('appearance'),
  typography('typography'),
  other('other');

  /// Creates a CockpitDiagnosticCategory.
  const CockpitDiagnosticCategory(this.jsonValue);

  final String jsonValue;

  static CockpitDiagnosticCategory fromJson(Object? json) {
    return values.firstWhere(
      (category) => category.jsonValue == json,
      orElse: () => throw ArgumentError.value(
        json,
        'json',
        'Unsupported diagnostic category.',
      ),
    );
  }
}

final class CockpitDiagnosticProperty {
  /// Creates a CockpitDiagnosticProperty.
  const CockpitDiagnosticProperty({
    required this.name,
    required this.value,
    required this.category,
  });

  final String name;
  final String value;
  final CockpitDiagnosticCategory category;

  /// Encodes this CockpitDiagnosticProperty as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'value': value,
    'category': category.jsonValue,
  };

  /// Decodes a CockpitDiagnosticProperty from a JSON object.
  factory CockpitDiagnosticProperty.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    return CockpitDiagnosticProperty(
      name: cockpitReadString(json['name'], '$path.name'),
      value: cockpitReadString(json['value'], '$path.value'),
      category: CockpitDiagnosticCategory.fromJson(json['category']),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitDiagnosticProperty &&
            other.name == name &&
            other.value == value &&
            other.category == category;
  }

  @override
  int get hashCode => Object.hash(name, value, category);
}

final class CockpitSnapshotLayout {
  /// Creates a CockpitSnapshotLayout.
  const CockpitSnapshotLayout({
    required this.width,
    required this.height,
    required this.dx,
    required this.dy,
    this.constraintsSummary,
  });

  final double width;
  final double height;
  final double dx;
  final double dy;
  final String? constraintsSummary;

  /// Encodes this CockpitSnapshotLayout as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'width': width,
    'height': height,
    'dx': dx,
    'dy': dy,
    if (constraintsSummary != null) 'constraintsSummary': constraintsSummary,
  };

  /// Decodes a CockpitSnapshotLayout from a JSON object.
  factory CockpitSnapshotLayout.fromJson(Map<String, Object?> json) {
    return CockpitSnapshotLayout(
      width: (json['width'] as num).toDouble(),
      height: (json['height'] as num).toDouble(),
      dx: (json['dx'] as num).toDouble(),
      dy: (json['dy'] as num).toDouble(),
      constraintsSummary: json['constraintsSummary'] as String?,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitSnapshotLayout &&
            other.width == width &&
            other.height == height &&
            other.dx == dx &&
            other.dy == dy &&
            other.constraintsSummary == constraintsSummary;
  }

  @override
  int get hashCode => Object.hash(width, height, dx, dy, constraintsSummary);
}

final class CockpitSnapshotContent {
  /// Creates a CockpitSnapshotContent.
  const CockpitSnapshotContent({this.displayLabel, this.textPreview});

  final String? displayLabel;
  final String? textPreview;

  /// Encodes this CockpitSnapshotContent as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    if (displayLabel != null) 'displayLabel': displayLabel,
    if (textPreview != null) 'textPreview': textPreview,
  };

  /// Decodes a CockpitSnapshotContent from a JSON object.
  factory CockpitSnapshotContent.fromJson(Map<String, Object?> json) {
    return CockpitSnapshotContent(
      displayLabel: json['displayLabel'] as String?,
      textPreview: json['textPreview'] as String?,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitSnapshotContent &&
            other.displayLabel == displayLabel &&
            other.textPreview == textPreview;
  }

  @override
  int get hashCode => Object.hash(displayLabel, textPreview);
}

final class CockpitSnapshotStyle {
  /// Creates a CockpitSnapshotStyle.
  const CockpitSnapshotStyle({
    this.textColor,
    this.backgroundColor,
    this.fontSize,
    this.fontWeight,
    this.borderSummary,
    this.shadowSummary,
    this.opacity,
    this.transform,
  });

  final String? textColor;
  final String? backgroundColor;
  final double? fontSize;
  final String? fontWeight;
  final String? borderSummary;
  final String? shadowSummary;
  final double? opacity;
  final String? transform;

  /// Encodes this CockpitSnapshotStyle as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    if (textColor != null) 'textColor': textColor,
    if (backgroundColor != null) 'backgroundColor': backgroundColor,
    if (fontSize != null) 'fontSize': fontSize,
    if (fontWeight != null) 'fontWeight': fontWeight,
    if (borderSummary != null) 'borderSummary': borderSummary,
    if (shadowSummary != null) 'shadowSummary': shadowSummary,
    if (opacity != null) 'opacity': opacity,
    if (transform != null) 'transform': transform,
  };

  /// Decodes a CockpitSnapshotStyle from a JSON object.
  factory CockpitSnapshotStyle.fromJson(Map<String, Object?> json) {
    return CockpitSnapshotStyle(
      textColor: json['textColor'] as String?,
      backgroundColor: json['backgroundColor'] as String?,
      fontSize: (json['fontSize'] as num?)?.toDouble(),
      fontWeight: json['fontWeight'] as String?,
      borderSummary: json['borderSummary'] as String?,
      shadowSummary: json['shadowSummary'] as String?,
      opacity: (json['opacity'] as num?)?.toDouble(),
      transform: json['transform'] as String?,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitSnapshotStyle &&
            other.textColor == textColor &&
            other.backgroundColor == backgroundColor &&
            other.fontSize == fontSize &&
            other.fontWeight == fontWeight &&
            other.borderSummary == borderSummary &&
            other.shadowSummary == shadowSummary &&
            other.opacity == opacity &&
            other.transform == transform;
  }

  @override
  int get hashCode => Object.hash(
    textColor,
    backgroundColor,
    fontSize,
    fontWeight,
    borderSummary,
    shadowSummary,
    opacity,
    transform,
  );
}

final class CockpitSnapshotAncestor {
  /// Creates a CockpitSnapshotAncestor.
  const CockpitSnapshotAncestor({
    required this.typeName,
    this.role,
    this.cockpitId,
    this.semanticId,
    this.keyValue,
    this.textPreview,
    this.tooltip,
    this.routeName,
    this.path,
  });

  final String typeName;
  final String? role;
  final String? cockpitId;
  final String? semanticId;
  final String? keyValue;
  final String? textPreview;
  final String? tooltip;
  final String? routeName;
  final String? path;

  /// Encodes this CockpitSnapshotAncestor as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'typeName': typeName,
    if (role != null) 'role': role,
    if (cockpitId != null) 'cockpitId': cockpitId,
    if (semanticId != null) 'semanticId': semanticId,
    if (keyValue != null) 'keyValue': keyValue,
    if (textPreview != null) 'textPreview': textPreview,
    if (tooltip != null) 'tooltip': tooltip,
    if (routeName != null) 'routeName': routeName,
    if (path != null) 'path': path,
  };

  /// Decodes a CockpitSnapshotAncestor from a JSON object.
  factory CockpitSnapshotAncestor.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    return CockpitSnapshotAncestor(
      typeName: cockpitReadString(json['typeName'], '$path.typeName'),
      role: cockpitReadOptionalString(json['role'], '$path.role'),
      cockpitId: cockpitReadOptionalString(
        json['cockpitId'],
        '$path.cockpitId',
      ),
      semanticId: cockpitReadOptionalString(
        json['semanticId'],
        '$path.semanticId',
      ),
      keyValue: cockpitReadOptionalString(json['keyValue'], '$path.keyValue'),
      textPreview: cockpitReadOptionalString(
        json['textPreview'],
        '$path.textPreview',
      ),
      tooltip: cockpitReadOptionalString(json['tooltip'], '$path.tooltip'),
      routeName: cockpitReadOptionalString(
        json['routeName'],
        '$path.routeName',
      ),
      path: cockpitReadOptionalString(json['path'], '$path.path'),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitSnapshotAncestor &&
            other.typeName == typeName &&
            other.role == role &&
            other.cockpitId == cockpitId &&
            other.semanticId == semanticId &&
            other.keyValue == keyValue &&
            other.textPreview == textPreview &&
            other.tooltip == tooltip &&
            other.routeName == routeName &&
            other.path == path;
  }

  @override
  int get hashCode => Object.hash(
    typeName,
    role,
    cockpitId,
    semanticId,
    keyValue,
    textPreview,
    tooltip,
    routeName,
    path,
  );
}

final class CockpitSnapshotSummary {
  /// Creates a CockpitSnapshotSummary.
  const CockpitSnapshotSummary({
    required this.visibleTargetCount,
    required this.targetsWithCockpitIdCount,
    required this.targetsWithTextCount,
    required this.styleDetailsIncluded,
    required this.diagnosticPropertiesIncluded,
    required this.ancestorSummariesIncluded,
    required this.rebuildSummaryIncluded,
    required this.accessibilitySummaryIncluded,
  });

  final int visibleTargetCount;
  final int targetsWithCockpitIdCount;
  final int targetsWithTextCount;
  final bool styleDetailsIncluded;
  final bool diagnosticPropertiesIncluded;
  final bool ancestorSummariesIncluded;
  final bool rebuildSummaryIncluded;
  final bool accessibilitySummaryIncluded;

  /// Encodes this CockpitSnapshotSummary as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'visibleTargetCount': visibleTargetCount,
    'targetsWithCockpitIdCount': targetsWithCockpitIdCount,
    'targetsWithTextCount': targetsWithTextCount,
    'styleDetailsIncluded': styleDetailsIncluded,
    'diagnosticPropertiesIncluded': diagnosticPropertiesIncluded,
    'ancestorSummariesIncluded': ancestorSummariesIncluded,
    'rebuildSummaryIncluded': rebuildSummaryIncluded,
    'accessibilitySummaryIncluded': accessibilitySummaryIncluded,
  };

  /// Decodes a CockpitSnapshotSummary from a JSON object.
  factory CockpitSnapshotSummary.fromJson(Map<String, Object?> json) {
    return CockpitSnapshotSummary(
      visibleTargetCount: json['visibleTargetCount'] as int? ?? 0,
      targetsWithCockpitIdCount: json['targetsWithCockpitIdCount'] as int? ?? 0,
      targetsWithTextCount: json['targetsWithTextCount'] as int? ?? 0,
      styleDetailsIncluded: json['styleDetailsIncluded'] as bool? ?? false,
      diagnosticPropertiesIncluded:
          json['diagnosticPropertiesIncluded'] as bool? ?? false,
      ancestorSummariesIncluded:
          json['ancestorSummariesIncluded'] as bool? ?? false,
      rebuildSummaryIncluded: json['rebuildSummaryIncluded'] as bool? ?? false,
      accessibilitySummaryIncluded:
          json['accessibilitySummaryIncluded'] as bool? ?? false,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitSnapshotSummary &&
            other.visibleTargetCount == visibleTargetCount &&
            other.targetsWithCockpitIdCount == targetsWithCockpitIdCount &&
            other.targetsWithTextCount == targetsWithTextCount &&
            other.styleDetailsIncluded == styleDetailsIncluded &&
            other.diagnosticPropertiesIncluded ==
                diagnosticPropertiesIncluded &&
            other.ancestorSummariesIncluded == ancestorSummariesIncluded &&
            other.rebuildSummaryIncluded == rebuildSummaryIncluded &&
            other.accessibilitySummaryIncluded == accessibilitySummaryIncluded;
  }

  @override
  int get hashCode => Object.hash(
    visibleTargetCount,
    targetsWithCockpitIdCount,
    targetsWithTextCount,
    styleDetailsIncluded,
    diagnosticPropertiesIncluded,
    ancestorSummariesIncluded,
    rebuildSummaryIncluded,
    accessibilitySummaryIncluded,
  );
}

final class CockpitFocusSnapshot {
  /// Creates a CockpitFocusSnapshot.
  const CockpitFocusSnapshot({
    required this.hasPrimaryFocus,
    this.primaryFocusDebugLabel,
    this.primaryFocusWidgetType,
    this.primaryFocusElementType,
    this.primaryFocusLabel,
    this.isTextInputFocus = false,
  });

  final bool hasPrimaryFocus;
  final String? primaryFocusDebugLabel;
  final String? primaryFocusWidgetType;
  final String? primaryFocusElementType;
  final String? primaryFocusLabel;
  final bool isTextInputFocus;

  /// Encodes this CockpitFocusSnapshot as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'hasPrimaryFocus': hasPrimaryFocus,
    if (primaryFocusDebugLabel != null)
      'primaryFocusDebugLabel': primaryFocusDebugLabel,
    if (primaryFocusWidgetType != null)
      'primaryFocusWidgetType': primaryFocusWidgetType,
    if (primaryFocusElementType != null)
      'primaryFocusElementType': primaryFocusElementType,
    if (primaryFocusLabel != null) 'primaryFocusLabel': primaryFocusLabel,
    'isTextInputFocus': isTextInputFocus,
  };

  /// Decodes a CockpitFocusSnapshot from a JSON object.
  factory CockpitFocusSnapshot.fromJson(Map<String, Object?> json) {
    return CockpitFocusSnapshot(
      hasPrimaryFocus: json['hasPrimaryFocus'] as bool? ?? false,
      primaryFocusDebugLabel: json['primaryFocusDebugLabel'] as String?,
      primaryFocusWidgetType: json['primaryFocusWidgetType'] as String?,
      primaryFocusElementType: json['primaryFocusElementType'] as String?,
      primaryFocusLabel: json['primaryFocusLabel'] as String?,
      isTextInputFocus: json['isTextInputFocus'] as bool? ?? false,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitFocusSnapshot &&
            other.hasPrimaryFocus == hasPrimaryFocus &&
            other.primaryFocusDebugLabel == primaryFocusDebugLabel &&
            other.primaryFocusWidgetType == primaryFocusWidgetType &&
            other.primaryFocusElementType == primaryFocusElementType &&
            other.primaryFocusLabel == primaryFocusLabel &&
            other.isTextInputFocus == isTextInputFocus;
  }

  @override
  int get hashCode => Object.hash(
    hasPrimaryFocus,
    primaryFocusDebugLabel,
    primaryFocusWidgetType,
    primaryFocusElementType,
    primaryFocusLabel,
    isTextInputFocus,
  );
}

final class CockpitSnapshotTarget {
  /// Creates a CockpitSnapshotTarget.
  CockpitSnapshotTarget({
    required this.registrationId,
    this.cockpitId,
    this.semanticId,
    this.keyValue,
    this.text,
    List<String> textParts = const <String>[],
    this.tooltip,
    this.typeName,
    this.role,
    this.path,
    this.scrollablePath,
    this.scrollableKeyValue,
    this.scrollableTypeName,
    required this.routeName,
    this.visible = true,
    this.coveredByOverlay = false,
    List<CockpitCommandType> supportedCommands = const <CockpitCommandType>[],
    this.control,
    this.layout,
    this.content,
    this.style,
    List<CockpitSnapshotAncestor> ancestors = const <CockpitSnapshotAncestor>[],
    List<CockpitDiagnosticProperty> diagnosticProperties =
        const <CockpitDiagnosticProperty>[],
  }) : textParts = List.unmodifiable(textParts),
       supportedCommands = List.unmodifiable(supportedCommands),
       ancestors = List.unmodifiable(ancestors),
       diagnosticProperties = List.unmodifiable(diagnosticProperties);

  final String registrationId;
  final String? cockpitId;
  final String? semanticId;
  final String? keyValue;
  final String? text;
  final List<String> textParts;
  final String? tooltip;
  final String? typeName;
  final String? role;
  final String? path;
  final String? scrollablePath;
  final String? scrollableKeyValue;
  final String? scrollableTypeName;
  final String routeName;
  final bool visible;

  /// Whether an inactive modal route (dialog, sheet, menu) covers this target.
  final bool coveredByOverlay;
  final List<CockpitCommandType> supportedCommands;
  final CockpitControlState? control;
  final CockpitSnapshotLayout? layout;
  final CockpitSnapshotContent? content;
  final CockpitSnapshotStyle? style;
  final List<CockpitSnapshotAncestor> ancestors;
  final List<CockpitDiagnosticProperty> diagnosticProperties;

  static const ListEquality<CockpitCommandType> _commandListEquality =
      ListEquality<CockpitCommandType>();
  static const ListEquality<String> _textPartListEquality =
      ListEquality<String>();
  static const ListEquality<CockpitSnapshotAncestor> _ancestorListEquality =
      ListEquality<CockpitSnapshotAncestor>();
  static const ListEquality<CockpitDiagnosticProperty> _propertyListEquality =
      ListEquality<CockpitDiagnosticProperty>();

  String? get displayLabel =>
      cockpitId ?? semanticId ?? text ?? tooltip ?? keyValue ?? typeName;

  /// Encodes this CockpitSnapshotTarget as a JSON object.
  Map<String, Object?> toJson() => {
    'registrationId': registrationId,
    if (cockpitId != null) 'cockpitId': cockpitId,
    if (semanticId != null) 'semanticId': semanticId,
    if (keyValue != null) 'keyValue': keyValue,
    if (text != null) 'text': text,
    if (textParts.isNotEmpty) 'textParts': textParts,
    if (tooltip != null) 'tooltip': tooltip,
    if (typeName != null) 'typeName': typeName,
    if (role != null) 'role': role,
    if (path != null) 'path': path,
    if (scrollablePath != null) 'scrollablePath': scrollablePath,
    if (scrollableKeyValue != null) 'scrollableKeyValue': scrollableKeyValue,
    if (scrollableTypeName != null) 'scrollableTypeName': scrollableTypeName,
    'routeName': routeName,
    if (!visible) 'visible': false,
    if (coveredByOverlay) 'coveredByOverlay': true,
    'supportedCommands': supportedCommands
        .map((command) => command.name)
        .toList(),
    if (control != null) 'control': control!.toJson(),
    if (layout != null) 'layout': layout!.toJson(),
    if (content != null) 'content': content!.toJson(),
    if (style != null) 'style': style!.toJson(),
    'ancestors': ancestors.map((ancestor) => ancestor.toJson()).toList(),
    'diagnosticProperties': diagnosticProperties
        .map((property) => property.toJson())
        .toList(),
  };

  /// Decodes a CockpitSnapshotTarget from a JSON object.
  factory CockpitSnapshotTarget.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    final layoutJson = cockpitReadOptionalObject(
      json['layout'],
      '$path.layout',
    );
    final contentJson = cockpitReadOptionalObject(
      json['content'],
      '$path.content',
    );
    final styleJson = cockpitReadOptionalObject(json['style'], '$path.style');
    final controlJson = cockpitReadOptionalObject(
      json['control'],
      '$path.control',
    );
    final rawCommands = json['supportedCommands'] == null
        ? const <Object?>[]
        : cockpitReadList(json['supportedCommands'], '$path.supportedCommands');
    final rawAncestors = json['ancestors'] == null
        ? const <Object?>[]
        : cockpitReadList(json['ancestors'], '$path.ancestors');
    final rawProperties = json['diagnosticProperties'] == null
        ? const <Object?>[]
        : cockpitReadList(
            json['diagnosticProperties'],
            '$path.diagnosticProperties',
          );
    return CockpitSnapshotTarget(
      registrationId: cockpitReadString(
        json['registrationId'],
        '$path.registrationId',
      ),
      cockpitId: cockpitReadOptionalString(
        json['cockpitId'],
        '$path.cockpitId',
      ),
      semanticId: cockpitReadOptionalString(
        json['semanticId'],
        '$path.semanticId',
      ),
      keyValue: cockpitReadOptionalString(json['keyValue'], '$path.keyValue'),
      text: cockpitReadOptionalString(json['text'], '$path.text'),
      textParts: json['textParts'] == null
          ? const <String>[]
          : cockpitReadList(
              json['textParts'],
              '$path.textParts',
            ).whereType<String>().toList(growable: false),
      tooltip: cockpitReadOptionalString(json['tooltip'], '$path.tooltip'),
      typeName: cockpitReadOptionalString(json['typeName'], '$path.typeName'),
      role: cockpitReadOptionalString(json['role'], '$path.role'),
      path: cockpitReadOptionalString(json['path'], '$path.path'),
      scrollablePath: cockpitReadOptionalString(
        json['scrollablePath'],
        '$path.scrollablePath',
      ),
      scrollableKeyValue: cockpitReadOptionalString(
        json['scrollableKeyValue'],
        '$path.scrollableKeyValue',
      ),
      scrollableTypeName: cockpitReadOptionalString(
        json['scrollableTypeName'],
        '$path.scrollableTypeName',
      ),
      routeName: cockpitReadString(json['routeName'], '$path.routeName'),
      visible:
          cockpitReadOptionalBool(json['visible'], '$path.visible') ?? true,
      coveredByOverlay:
          cockpitReadOptionalBool(
            json['coveredByOverlay'],
            '$path.coveredByOverlay',
          ) ??
          false,
      supportedCommands: <CockpitCommandType>[
        for (var index = 0; index < rawCommands.length; index += 1)
          CockpitCommandType.fromJson(
            rawCommands[index],
            path: '$path.supportedCommands[$index]',
          ),
      ],
      control: controlJson == null
          ? null
          : CockpitControlState.fromJson(controlJson),
      layout: layoutJson == null
          ? null
          : CockpitSnapshotLayout.fromJson(layoutJson),
      content: contentJson == null
          ? null
          : CockpitSnapshotContent.fromJson(contentJson),
      style: styleJson == null
          ? null
          : CockpitSnapshotStyle.fromJson(styleJson),
      ancestors: <CockpitSnapshotAncestor>[
        for (var index = 0; index < rawAncestors.length; index += 1)
          CockpitSnapshotAncestor.fromJson(
            cockpitReadObject(rawAncestors[index], '$path.ancestors[$index]'),
            path: '$path.ancestors[$index]',
          ),
      ],
      diagnosticProperties: <CockpitDiagnosticProperty>[
        for (var index = 0; index < rawProperties.length; index += 1)
          CockpitDiagnosticProperty.fromJson(
            cockpitReadObject(
              rawProperties[index],
              '$path.diagnosticProperties[$index]',
            ),
            path: '$path.diagnosticProperties[$index]',
          ),
      ],
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitSnapshotTarget &&
            other.registrationId == registrationId &&
            other.cockpitId == cockpitId &&
            other.semanticId == semanticId &&
            other.keyValue == keyValue &&
            other.text == text &&
            _textPartListEquality.equals(other.textParts, textParts) &&
            other.tooltip == tooltip &&
            other.typeName == typeName &&
            other.role == role &&
            other.path == path &&
            other.scrollablePath == scrollablePath &&
            other.scrollableKeyValue == scrollableKeyValue &&
            other.scrollableTypeName == scrollableTypeName &&
            other.routeName == routeName &&
            other.visible == visible &&
            other.coveredByOverlay == coveredByOverlay &&
            other.control == control &&
            other.layout == layout &&
            other.content == content &&
            other.style == style &&
            _ancestorListEquality.equals(other.ancestors, ancestors) &&
            _propertyListEquality.equals(
              other.diagnosticProperties,
              diagnosticProperties,
            ) &&
            _commandListEquality.equals(
              other.supportedCommands,
              supportedCommands,
            );
  }

  @override
  int get hashCode => Object.hashAll(<Object?>[
    registrationId,
    cockpitId,
    semanticId,
    keyValue,
    text,
    _textPartListEquality.hash(textParts),
    tooltip,
    typeName,
    role,
    path,
    scrollablePath,
    scrollableKeyValue,
    scrollableTypeName,
    routeName,
    visible,
    coveredByOverlay,
    control,
    layout,
    content,
    style,
    _ancestorListEquality.hash(ancestors),
    _propertyListEquality.hash(diagnosticProperties),
    _commandListEquality.hash(supportedCommands),
  ]);
}

final class CockpitSnapshot {
  /// Creates a CockpitSnapshot.
  CockpitSnapshot({
    required this.routeName,
    List<CockpitSnapshotTarget> visibleTargets =
        const <CockpitSnapshotTarget>[],
    this.diagnosticLevel = CockpitSnapshotProfile.live,
    this.truncated = false,
    this.degradationReason,
    this.diagnosticsArtifactRef,
    this.treeArtifactRef,
    this.summary,
    this.network,
    this.runtime,
    this.rebuild,
    this.accessibility,
    this.focus,
    this.tree,
  }) : visibleTargets = List.unmodifiable(visibleTargets);

  final String? routeName;
  final List<CockpitSnapshotTarget> visibleTargets;
  final CockpitSnapshotProfile diagnosticLevel;
  final bool truncated;

  /// Why this snapshot may not reflect the latest completed visual frame.
  final String? degradationReason;
  final CockpitArtifactRef? diagnosticsArtifactRef;
  final CockpitArtifactRef? treeArtifactRef;
  final CockpitSnapshotSummary? summary;
  final CockpitNetworkSnapshot? network;
  final CockpitRuntimeSnapshot? runtime;
  final CockpitRebuildSnapshot? rebuild;
  final CockpitAccessibilitySummary? accessibility;
  final CockpitFocusSnapshot? focus;
  final CockpitWidgetTree? tree;

  static const ListEquality<CockpitSnapshotTarget> _targetListEquality =
      ListEquality<CockpitSnapshotTarget>();

  /// Encodes this CockpitSnapshot as a JSON object.
  Map<String, Object?> toJson() => {
    if (routeName != null) 'routeName': routeName,
    'visibleTargets': visibleTargets.map((target) => target.toJson()).toList(),
    'diagnosticLevel': diagnosticLevel.jsonValue,
    'truncated': truncated,
    if (degradationReason != null) 'degradationReason': degradationReason,
    if (diagnosticsArtifactRef != null)
      'diagnosticsArtifactRef': diagnosticsArtifactRef!.toJson(),
    if (treeArtifactRef != null) 'treeArtifactRef': treeArtifactRef!.toJson(),
    if (summary != null) 'summary': summary!.toJson(),
    if (network != null) 'network': network!.toJson(),
    if (runtime != null) 'runtime': runtime!.toJson(),
    if (rebuild != null) 'rebuild': rebuild!.toJson(),
    if (accessibility != null) 'accessibility': accessibility!.toJson(),
    if (focus != null) 'focus': focus!.toJson(),
    if (tree != null) 'tree': tree!.toJson(),
  };

  /// Decodes a CockpitSnapshot from a JSON object.
  factory CockpitSnapshot.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    final diagnosticsArtifactJson =
        json['diagnosticsArtifactRef'] as Map<Object?, Object?>?;
    final treeArtifactJson = json['treeArtifactRef'] as Map<Object?, Object?>?;
    final summaryJson = json['summary'] as Map<Object?, Object?>?;
    final networkJson = json['network'] as Map<Object?, Object?>?;
    final runtimeJson = json['runtime'] as Map<Object?, Object?>?;
    final rebuildJson = json['rebuild'] as Map<Object?, Object?>?;
    final accessibilityJson = json['accessibility'] as Map<Object?, Object?>?;
    final focusJson = json['focus'] as Map<Object?, Object?>?;
    final treeJson = json['tree'] as Map<Object?, Object?>?;
    final rawTargets =
        json['visibleTargets'] as List<Object?>? ?? const <Object?>[];
    return CockpitSnapshot(
      routeName: json['routeName'] as String?,
      visibleTargets: <CockpitSnapshotTarget>[
        for (var index = 0; index < rawTargets.length; index += 1)
          CockpitSnapshotTarget.fromJson(
            Map<String, Object?>.from(
              rawTargets[index] as Map<Object?, Object?>,
            ),
            path: '$path.visibleTargets[$index]',
          ),
      ],
      diagnosticLevel: json['diagnosticLevel'] == null
          ? CockpitSnapshotProfile.live
          : CockpitSnapshotProfile.fromJson(json['diagnosticLevel']),
      truncated: json['truncated'] as bool? ?? false,
      degradationReason: json['degradationReason'] as String?,
      diagnosticsArtifactRef: diagnosticsArtifactJson == null
          ? null
          : CockpitArtifactRef.fromJson(
              Map<String, Object?>.from(diagnosticsArtifactJson),
            ),
      treeArtifactRef: treeArtifactJson == null
          ? null
          : CockpitArtifactRef.fromJson(
              Map<String, Object?>.from(treeArtifactJson),
            ),
      summary: summaryJson == null
          ? null
          : CockpitSnapshotSummary.fromJson(
              Map<String, Object?>.from(summaryJson),
            ),
      network: networkJson == null
          ? null
          : CockpitNetworkSnapshot.fromJson(
              Map<String, Object?>.from(networkJson),
            ),
      runtime: runtimeJson == null
          ? null
          : CockpitRuntimeSnapshot.fromJson(
              Map<String, Object?>.from(runtimeJson),
            ),
      rebuild: rebuildJson == null
          ? null
          : CockpitRebuildSnapshot.fromJson(
              Map<String, Object?>.from(rebuildJson),
            ),
      accessibility: accessibilityJson == null
          ? null
          : CockpitAccessibilitySummary.fromJson(
              Map<String, Object?>.from(accessibilityJson),
            ),
      focus: focusJson == null
          ? null
          : CockpitFocusSnapshot.fromJson(Map<String, Object?>.from(focusJson)),
      tree: treeJson == null
          ? null
          : CockpitWidgetTree.fromJson(
              Map<String, Object?>.from(treeJson),
              path: '$path.tree',
            ),
    );
  }

  /// Returns a copy of this CockpitSnapshot with supplied fields replaced.
  CockpitSnapshot copyWith({
    String? routeName,
    List<CockpitSnapshotTarget>? visibleTargets,
    CockpitSnapshotProfile? diagnosticLevel,
    bool? truncated,
    String? degradationReason,
    CockpitArtifactRef? diagnosticsArtifactRef,
    CockpitArtifactRef? treeArtifactRef,
    CockpitSnapshotSummary? summary,
    CockpitNetworkSnapshot? network,
    CockpitRuntimeSnapshot? runtime,
    CockpitRebuildSnapshot? rebuild,
    CockpitAccessibilitySummary? accessibility,
    CockpitFocusSnapshot? focus,
    CockpitWidgetTree? tree,
  }) {
    return CockpitSnapshot(
      routeName: routeName ?? this.routeName,
      visibleTargets: visibleTargets ?? this.visibleTargets,
      diagnosticLevel: diagnosticLevel ?? this.diagnosticLevel,
      truncated: truncated ?? this.truncated,
      degradationReason: degradationReason ?? this.degradationReason,
      diagnosticsArtifactRef:
          diagnosticsArtifactRef ?? this.diagnosticsArtifactRef,
      treeArtifactRef: treeArtifactRef ?? this.treeArtifactRef,
      summary: summary ?? this.summary,
      network: network ?? this.network,
      runtime: runtime ?? this.runtime,
      rebuild: rebuild ?? this.rebuild,
      accessibility: accessibility ?? this.accessibility,
      focus: focus ?? this.focus,
      tree: tree ?? this.tree,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitSnapshot &&
            other.routeName == routeName &&
            other.diagnosticLevel == diagnosticLevel &&
            other.truncated == truncated &&
            other.degradationReason == degradationReason &&
            other.diagnosticsArtifactRef == diagnosticsArtifactRef &&
            other.treeArtifactRef == treeArtifactRef &&
            other.summary == summary &&
            other.network == network &&
            other.runtime == runtime &&
            other.rebuild == rebuild &&
            other.accessibility == accessibility &&
            other.focus == focus &&
            other.tree == tree &&
            _targetListEquality.equals(other.visibleTargets, visibleTargets);
  }

  @override
  int get hashCode => Object.hash(
    routeName,
    diagnosticLevel,
    truncated,
    degradationReason,
    diagnosticsArtifactRef,
    treeArtifactRef,
    summary,
    network,
    runtime,
    rebuild,
    accessibility,
    focus,
    tree,
    _targetListEquality.hash(visibleTargets),
  );
}
