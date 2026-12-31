import 'package:collection/collection.dart';

import '../control/cockpit_command_type.dart';
import '../control/cockpit_locator.dart';
import '../foundation/cockpit_json_read.dart';
import 'cockpit_capability_profile.dart';

final class CockpitCapabilities {
  /// Creates a CockpitCapabilities.
  CockpitCapabilities({
    required this.platform,
    required this.transportType,
    required this.supportsInAppControl,
    required this.supportsFlutterViewCapture,
    required this.supportsNativeScreenCapture,
    required this.supportsHostAutomation,
    this.supportsViewportResize = false,
    this.viewportResizeAlternative,
    List<CockpitCommandType> supportedCommands = const <CockpitCommandType>[],
    List<CockpitLocatorKind> supportedLocatorStrategies =
        const <CockpitLocatorKind>[],
    this.capabilityProfile,
  }) : supportedCommands = List.unmodifiable(supportedCommands),
       supportedLocatorStrategies = List.unmodifiable(
         supportedLocatorStrategies,
       );

  final String platform;
  final String transportType;
  final bool supportsInAppControl;
  final bool supportsFlutterViewCapture;
  final bool supportsNativeScreenCapture;
  final bool supportsHostAutomation;
  final bool supportsViewportResize;
  final String? viewportResizeAlternative;
  final List<CockpitCommandType> supportedCommands;
  final List<CockpitLocatorKind> supportedLocatorStrategies;
  final CockpitCapabilityProfile? capabilityProfile;

  static const ListEquality<CockpitCommandType> _commandListEquality =
      ListEquality<CockpitCommandType>();
  static const ListEquality<CockpitLocatorKind> _locatorListEquality =
      ListEquality<CockpitLocatorKind>();

  /// Encodes this CockpitCapabilities as a JSON object.
  Map<String, Object?> toJson() => {
    'platform': platform,
    'transportType': transportType,
    'supportsInAppControl': supportsInAppControl,
    'supportsFlutterViewCapture': supportsFlutterViewCapture,
    'supportsNativeScreenCapture': supportsNativeScreenCapture,
    'supportsHostAutomation': supportsHostAutomation,
    'supportsViewportResize': supportsViewportResize,
    if (viewportResizeAlternative != null)
      'viewportResizeAlternative': viewportResizeAlternative,
    'supportedCommands': supportedCommands
        .map((command) => command.name)
        .toList(),
    'supportedLocatorStrategies': supportedLocatorStrategies
        .map((kind) => kind.name)
        .toList(),
    if (capabilityProfile != null)
      'capabilityProfile': capabilityProfile!.toJson(),
  };

  /// Decodes a CockpitCapabilities from a JSON object.
  factory CockpitCapabilities.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    final capabilityProfileJson = cockpitReadOptionalObject(
      json['capabilityProfile'],
      '$path.capabilityProfile',
    );
    final rawCommands = json['supportedCommands'] == null
        ? const <Object?>[]
        : cockpitReadList(json['supportedCommands'], '$path.supportedCommands');
    final rawLocators = json['supportedLocatorStrategies'] == null
        ? const <Object?>[]
        : cockpitReadList(
            json['supportedLocatorStrategies'],
            '$path.supportedLocatorStrategies',
          );
    return CockpitCapabilities(
      platform: cockpitReadString(json['platform'], '$path.platform'),
      transportType: cockpitReadString(
        json['transportType'],
        '$path.transportType',
      ),
      supportsInAppControl: cockpitReadBool(
        json['supportsInAppControl'],
        '$path.supportsInAppControl',
      ),
      supportsFlutterViewCapture: cockpitReadBool(
        json['supportsFlutterViewCapture'],
        '$path.supportsFlutterViewCapture',
      ),
      supportsNativeScreenCapture: cockpitReadBool(
        json['supportsNativeScreenCapture'],
        '$path.supportsNativeScreenCapture',
      ),
      supportsHostAutomation: cockpitReadBool(
        json['supportsHostAutomation'],
        '$path.supportsHostAutomation',
      ),
      supportsViewportResize:
          cockpitReadOptionalBool(
            json['supportsViewportResize'],
            '$path.supportsViewportResize',
          ) ??
          false,
      viewportResizeAlternative: cockpitReadOptionalString(
        json['viewportResizeAlternative'],
        '$path.viewportResizeAlternative',
      ),
      supportedCommands: <CockpitCommandType>[
        for (var index = 0; index < rawCommands.length; index += 1)
          CockpitCommandType.fromJson(
            rawCommands[index],
            path: '$path.supportedCommands[$index]',
          ),
      ],
      supportedLocatorStrategies: <CockpitLocatorKind>[
        for (var index = 0; index < rawLocators.length; index += 1)
          CockpitLocatorKind.fromJson(
            rawLocators[index],
            path: '$path.supportedLocatorStrategies[$index]',
          ),
      ],
      capabilityProfile: capabilityProfileJson == null
          ? null
          : CockpitCapabilityProfile.fromJson(capabilityProfileJson),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitCapabilities &&
            other.platform == platform &&
            other.transportType == transportType &&
            other.supportsInAppControl == supportsInAppControl &&
            other.supportsFlutterViewCapture == supportsFlutterViewCapture &&
            other.supportsNativeScreenCapture == supportsNativeScreenCapture &&
            other.supportsHostAutomation == supportsHostAutomation &&
            other.supportsViewportResize == supportsViewportResize &&
            other.viewportResizeAlternative == viewportResizeAlternative &&
            other.capabilityProfile == capabilityProfile &&
            _commandListEquality.equals(
              other.supportedCommands,
              supportedCommands,
            ) &&
            _locatorListEquality.equals(
              other.supportedLocatorStrategies,
              supportedLocatorStrategies,
            );
  }

  @override
  int get hashCode => Object.hash(
    platform,
    transportType,
    supportsInAppControl,
    supportsFlutterViewCapture,
    supportsNativeScreenCapture,
    supportsHostAutomation,
    supportsViewportResize,
    viewportResizeAlternative,
    capabilityProfile,
    _commandListEquality.hash(supportedCommands),
    _locatorListEquality.hash(supportedLocatorStrategies),
  );
}
