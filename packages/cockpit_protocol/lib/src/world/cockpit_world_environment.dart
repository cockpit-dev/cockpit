import '../foundation/cockpit_foundation_value_reader.dart';
import 'cockpit_world_validation.dart';

/// Allowed `TargetPlatform` names in `environment.platform`.
const Set<String> cockpitWorldSupportedPlatforms = <String>{
  'android',
  'fuchsia',
  'iOS',
  'linux',
  'macOS',
  'windows',
};

/// Allowed brightness names in `environment.brightness`.
const Set<String> cockpitWorldSupportedBrightnesses = <String>{'light', 'dark'};

/// Logical viewport override declared by a `cockpit.world/v1` environment.
final class CockpitWorldViewport {
  CockpitWorldViewport({
    required this.width,
    required this.height,
    this.devicePixelRatio,
  }) {
    if (!width.isFinite || width <= 0 || width > 16384) {
      throw const FormatException(
        'viewport.width must be finite and in (0, 16384].',
      );
    }
    if (!height.isFinite || height <= 0 || height > 16384) {
      throw const FormatException(
        'viewport.height must be finite and in (0, 16384].',
      );
    }
    if (devicePixelRatio != null &&
        (!devicePixelRatio!.isFinite ||
            devicePixelRatio! < 0.5 ||
            devicePixelRatio! > 8.0)) {
      throw const FormatException(
        'viewport.devicePixelRatio must be finite and in [0.5, 8.0].',
      );
    }
  }

  final double width;
  final double height;
  final double? devicePixelRatio;

  Map<String, Object?> toJson() => <String, Object?>{
    'width': width,
    'height': height,
    if (devicePixelRatio != null) 'devicePixelRatio': devicePixelRatio,
  };

  factory CockpitWorldViewport.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    CockpitFoundationValueReader.keys(
      json,
      const <String>{'width', 'height', 'devicePixelRatio'},
      path,
      required: const <String>{'width', 'height'},
    );
    double readNum(String key) {
      final raw = json[key];
      if (raw is! num || !raw.isFinite) {
        throw FormatException('Expected a finite number at $path.$key.');
      }
      return raw.toDouble();
    }

    return CockpitWorldViewport(
      width: readNum('width'),
      height: readNum('height'),
      devicePixelRatio: json.containsKey('devicePixelRatio')
          ? readNum('devicePixelRatio')
          : null,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitWorldViewport &&
            other.width == width &&
            other.height == height &&
            other.devicePixelRatio == devicePixelRatio;
  }

  @override
  int get hashCode => Object.hash(width, height, devicePixelRatio);
}

/// Safe-area padding override declared by a `cockpit.world/v1` environment.
final class CockpitWorldSafeArea {
  CockpitWorldSafeArea({
    this.top = 0,
    this.bottom = 0,
    this.left = 0,
    this.right = 0,
  }) {
    for (final entry in <String, double>{
      'top': top,
      'bottom': bottom,
      'left': left,
      'right': right,
    }.entries) {
      if (!entry.value.isFinite || entry.value < 0 || entry.value > 1000) {
        throw FormatException(
          'safeArea.${entry.key} must be finite and in [0, 1000].',
        );
      }
    }
  }

  final double top;
  final double bottom;
  final double left;
  final double right;

  Map<String, Object?> toJson() => <String, Object?>{
    'top': top,
    'bottom': bottom,
    'left': left,
    'right': right,
  };

  factory CockpitWorldSafeArea.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    CockpitFoundationValueReader.keys(json, const <String>{
      'top',
      'bottom',
      'left',
      'right',
    }, path);
    double readInset(String key) {
      if (!json.containsKey(key)) {
        return 0;
      }
      final raw = json[key];
      if (raw is! num || !raw.isFinite) {
        throw FormatException('Expected a finite number at $path.$key.');
      }
      return raw.toDouble();
    }

    return CockpitWorldSafeArea(
      top: readInset('top'),
      bottom: readInset('bottom'),
      left: readInset('left'),
      right: readInset('right'),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitWorldSafeArea &&
            other.top == top &&
            other.bottom == bottom &&
            other.left == left &&
            other.right == right;
  }

  @override
  int get hashCode => Object.hash(top, bottom, left, right);
}

/// Deterministic rendering and clock overrides for a `cockpit.world/v1` world.
final class CockpitWorldEnvironment {
  CockpitWorldEnvironment({
    this.viewport,
    this.platform,
    this.brightness,
    this.locale,
    this.textScale,
    this.safeArea,
    this.disableAnimations,
    this.boldText,
    this.highContrast,
    this.accessibleNavigation,
    this.alwaysUse24HourFormat,
    this.deterministicCursor,
    this.freezeAnimationsOnCapture,
    this.clock,
  }) {
    if (platform != null &&
        !cockpitWorldSupportedPlatforms.contains(platform)) {
      throw FormatException(
        'Unsupported environment.platform "$platform". Expected one of '
        '${cockpitWorldSupportedPlatforms.join(', ')}.',
      );
    }
    if (brightness != null &&
        !cockpitWorldSupportedBrightnesses.contains(brightness)) {
      throw FormatException(
        'Unsupported environment.brightness "$brightness". Expected light or dark.',
      );
    }
    if (locale != null && !cockpitWorldLocalePattern.hasMatch(locale!)) {
      throw FormatException('Invalid BCP-47 locale "$locale".');
    }
    if (textScale != null &&
        (!textScale!.isFinite || textScale! < 0.5 || textScale! > 4.0)) {
      throw const FormatException(
        'environment.textScale must be finite and in [0.5, 4.0].',
      );
    }
    if (clock != null) {
      CockpitFoundationValueReader.utcDateTime(clock!, r'$.clock');
    }
  }

  final CockpitWorldViewport? viewport;
  final String? platform;
  final String? brightness;
  final String? locale;
  final double? textScale;
  final CockpitWorldSafeArea? safeArea;
  final bool? disableAnimations;
  final bool? boldText;
  final bool? highContrast;
  final bool? accessibleNavigation;
  final bool? alwaysUse24HourFormat;
  final bool? deterministicCursor;
  final bool? freezeAnimationsOnCapture;
  final DateTime? clock;

  bool get isEmpty =>
      viewport == null &&
      platform == null &&
      brightness == null &&
      locale == null &&
      textScale == null &&
      safeArea == null &&
      disableAnimations == null &&
      boldText == null &&
      highContrast == null &&
      accessibleNavigation == null &&
      alwaysUse24HourFormat == null &&
      deterministicCursor == null &&
      freezeAnimationsOnCapture == null &&
      clock == null;

  Map<String, Object?> toJson() => <String, Object?>{
    if (viewport != null) 'viewport': viewport!.toJson(),
    if (platform != null) 'platform': platform,
    if (brightness != null) 'brightness': brightness,
    if (locale != null) 'locale': locale,
    if (textScale != null) 'textScale': textScale,
    if (safeArea != null) 'safeArea': safeArea!.toJson(),
    if (disableAnimations != null) 'disableAnimations': disableAnimations,
    if (boldText != null) 'boldText': boldText,
    if (highContrast != null) 'highContrast': highContrast,
    if (accessibleNavigation != null)
      'accessibleNavigation': accessibleNavigation,
    if (alwaysUse24HourFormat != null)
      'alwaysUse24HourFormat': alwaysUse24HourFormat,
    if (deterministicCursor != null) 'deterministicCursor': deterministicCursor,
    if (freezeAnimationsOnCapture != null)
      'freezeAnimationsOnCapture': freezeAnimationsOnCapture,
    if (clock != null) 'clock': clock!.toUtc().toIso8601String(),
  };

  factory CockpitWorldEnvironment.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    CockpitFoundationValueReader.keys(json, const <String>{
      'viewport',
      'platform',
      'brightness',
      'locale',
      'textScale',
      'safeArea',
      'disableAnimations',
      'boldText',
      'highContrast',
      'accessibleNavigation',
      'alwaysUse24HourFormat',
      'deterministicCursor',
      'freezeAnimationsOnCapture',
      'clock',
    }, path);
    bool? readBool(String key) => json.containsKey(key)
        ? CockpitFoundationValueReader.boolean(json[key], '$path.$key')
        : null;
    double? readScale() {
      if (!json.containsKey('textScale')) {
        return null;
      }
      final raw = json['textScale'];
      if (raw is! num || !raw.isFinite) {
        throw FormatException('Expected a finite number at $path.textScale.');
      }
      return raw.toDouble();
    }

    return CockpitWorldEnvironment(
      viewport: json.containsKey('viewport')
          ? CockpitWorldViewport.fromJson(
              CockpitFoundationValueReader.object(
                json['viewport'],
                '$path.viewport',
              ),
              path: '$path.viewport',
            )
          : null,
      platform: json.containsKey('platform')
          ? CockpitFoundationValueReader.string(
              json['platform'],
              '$path.platform',
              maximum: 32,
            )
          : null,
      brightness: json.containsKey('brightness')
          ? CockpitFoundationValueReader.string(
              json['brightness'],
              '$path.brightness',
              maximum: 16,
            )
          : null,
      locale: json.containsKey('locale')
          ? CockpitFoundationValueReader.string(
              json['locale'],
              '$path.locale',
              maximum: 32,
            )
          : null,
      textScale: readScale(),
      safeArea: json.containsKey('safeArea')
          ? CockpitWorldSafeArea.fromJson(
              CockpitFoundationValueReader.object(
                json['safeArea'],
                '$path.safeArea',
              ),
              path: '$path.safeArea',
            )
          : null,
      disableAnimations: readBool('disableAnimations'),
      boldText: readBool('boldText'),
      highContrast: readBool('highContrast'),
      accessibleNavigation: readBool('accessibleNavigation'),
      alwaysUse24HourFormat: readBool('alwaysUse24HourFormat'),
      deterministicCursor: readBool('deterministicCursor'),
      freezeAnimationsOnCapture: readBool('freezeAnimationsOnCapture'),
      clock: json.containsKey('clock')
          ? parseStrictWorldUtcDateTime(json['clock'], '$path.clock')
          : null,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitWorldEnvironment &&
            other.viewport == viewport &&
            other.platform == platform &&
            other.brightness == brightness &&
            other.locale == locale &&
            other.textScale == textScale &&
            other.safeArea == safeArea &&
            other.disableAnimations == disableAnimations &&
            other.boldText == boldText &&
            other.highContrast == highContrast &&
            other.accessibleNavigation == accessibleNavigation &&
            other.alwaysUse24HourFormat == alwaysUse24HourFormat &&
            other.deterministicCursor == deterministicCursor &&
            other.freezeAnimationsOnCapture == freezeAnimationsOnCapture &&
            other.clock == clock;
  }

  @override
  int get hashCode => Object.hash(
    viewport,
    platform,
    brightness,
    locale,
    textScale,
    safeArea,
    disableAnimations,
    boldText,
    highContrast,
    accessibleNavigation,
    alwaysUse24HourFormat,
    deterministicCursor,
    freezeAnimationsOnCapture,
    clock,
  );
}
