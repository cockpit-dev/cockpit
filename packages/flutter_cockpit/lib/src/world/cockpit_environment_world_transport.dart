import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'cockpit_world_asset_store.dart';
import 'cockpit_world_transport.dart';

final RegExp _bcp47LocalePattern = RegExp(
  r'^[A-Za-z]{2,3}(?:[_-][A-Za-z]{4})?(?:[_-](?:[A-Za-z]{2}|[0-9]{3}))?$',
);
final RegExp _bcp47Separator = RegExp(r'[_-]');

/// Parses a strict BCP-47 locale tag (supporting optional script and region
/// subtags such as `zh_Hans_CN` or `es-419`) into a Flutter [Locale].
Locale parseCockpitBcp47Locale(String raw) {
  if (!_bcp47LocalePattern.hasMatch(raw)) {
    throw FormatException('Invalid BCP-47 locale "$raw".');
  }
  final parts = raw.split(_bcp47Separator);
  final languageCode = parts[0].toLowerCase();
  if (parts.length == 1) {
    return Locale.fromSubtags(languageCode: languageCode);
  }
  if (parts.length == 2) {
    final second = parts[1];
    if (second.length == 4) {
      return Locale.fromSubtags(
        languageCode: languageCode,
        scriptCode: _titleCase(second),
      );
    }
    return Locale.fromSubtags(
      languageCode: languageCode,
      countryCode: second.toUpperCase(),
    );
  }
  return Locale.fromSubtags(
    languageCode: languageCode,
    scriptCode: _titleCase(parts[1]),
    countryCode: parts[2].toUpperCase(),
  );
}

String _titleCase(String value) =>
    '${value[0].toUpperCase()}${value.substring(1).toLowerCase()}';

TargetPlatform _parseTargetPlatform(String raw) => switch (raw) {
  'android' => TargetPlatform.android,
  'fuchsia' => TargetPlatform.fuchsia,
  'iOS' => TargetPlatform.iOS,
  'linux' => TargetPlatform.linux,
  'macOS' => TargetPlatform.macOS,
  'windows' => TargetPlatform.windows,
  _ => throw FormatException('Unsupported environment.platform "$raw".'),
};

Brightness _parseBrightness(String raw) => switch (raw) {
  'light' => Brightness.light,
  'dark' => Brightness.dark,
  _ => throw FormatException('Unsupported environment.brightness "$raw".'),
};

/// Immutable rendering, accessibility, and clock overrides derived from a
/// `cockpit.world/v1` environment declaration.
@immutable
final class CockpitEnvironmentOverride {
  const CockpitEnvironmentOverride({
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
  });

  static const CockpitEnvironmentOverride empty = CockpitEnvironmentOverride();

  factory CockpitEnvironmentOverride.fromProtocol(
    CockpitWorldEnvironment environment,
  ) {
    final safeArea = environment.safeArea;
    return CockpitEnvironmentOverride(
      viewport: environment.viewport,
      platform: environment.platform != null
          ? _parseTargetPlatform(environment.platform!)
          : null,
      brightness: environment.brightness != null
          ? _parseBrightness(environment.brightness!)
          : null,
      locale: environment.locale != null
          ? parseCockpitBcp47Locale(environment.locale!)
          : null,
      textScale: environment.textScale,
      safeArea: safeArea != null
          ? EdgeInsets.fromLTRB(
              safeArea.left,
              safeArea.top,
              safeArea.right,
              safeArea.bottom,
            )
          : null,
      disableAnimations: environment.disableAnimations,
      boldText: environment.boldText,
      highContrast: environment.highContrast,
      accessibleNavigation: environment.accessibleNavigation,
      alwaysUse24HourFormat: environment.alwaysUse24HourFormat,
      deterministicCursor: environment.deterministicCursor,
      freezeAnimationsOnCapture: environment.freezeAnimationsOnCapture,
      clock: environment.clock?.toUtc(),
    );
  }

  final CockpitWorldViewport? viewport;
  final TargetPlatform? platform;
  final Brightness? brightness;
  final Locale? locale;
  final double? textScale;
  final EdgeInsets? safeArea;
  final bool? disableAnimations;
  final bool? boldText;
  final bool? highContrast;
  final bool? accessibleNavigation;
  final bool? alwaysUse24HourFormat;
  final bool? deterministicCursor;
  final bool? freezeAnimationsOnCapture;
  final DateTime? clock;

  /// Whether any override affects [MediaQueryData].
  bool get hasMediaQueryOverrides =>
      viewport != null ||
      brightness != null ||
      textScale != null ||
      safeArea != null ||
      disableAnimations != null ||
      boldText != null ||
      highContrast != null ||
      accessibleNavigation != null ||
      alwaysUse24HourFormat != null;

  /// Whether no environment override field is set.
  bool get isEmpty =>
      !hasMediaQueryOverrides &&
      platform == null &&
      locale == null &&
      deterministicCursor == null &&
      freezeAnimationsOnCapture == null &&
      clock == null;

  /// Returns [base] with all configured `MediaQuery` overrides applied.
  MediaQueryData applyToMediaQuery(MediaQueryData base) {
    return base.copyWith(
      size: viewport != null
          ? Size(viewport!.width, viewport!.height)
          : base.size,
      devicePixelRatio: viewport?.devicePixelRatio ?? base.devicePixelRatio,
      textScaler: textScale != null
          ? TextScaler.linear(textScale!)
          : base.textScaler,
      padding: safeArea ?? base.padding,
      viewPadding: safeArea ?? base.viewPadding,
      platformBrightness: brightness ?? base.platformBrightness,
      disableAnimations: disableAnimations ?? base.disableAnimations,
      boldText: boldText ?? base.boldText,
      highContrast: highContrast ?? base.highContrast,
      accessibleNavigation: accessibleNavigation ?? base.accessibleNavigation,
      alwaysUse24HourFormat:
          alwaysUse24HourFormat ?? base.alwaysUse24HourFormat,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitEnvironmentOverride &&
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

/// Optional callback used to invoke app-registered fallback actions (such as
/// `setLocale` or `setThemeMode`) when collaborative binding is absent.
///
/// When a previously applied fallback override is cleared or omitted, the
/// transport invokes `setThemeMode` with `{'mode': 'system'}` and `setLocale`
/// with `{'locale': null}`. Returns true if the named action was handled,
/// false if not registered.
typedef CockpitEnvironmentFallbackAction =
    Future<bool> Function(String name, Map<String, Object?> arguments);

/// Transport driving L2 deterministic rendering environment, clock, debug
/// platform/cursor overrides, capture-scoped ticker freezing, and collaborative
/// locale/theme binding diagnostics.
final class CockpitEnvironmentWorldTransport implements CockpitWorldTransport {
  CockpitEnvironmentWorldTransport({
    Future<bool> Function(CockpitWorldViewport? viewport)? onViewportChange,
    CockpitEnvironmentFallbackAction? onFallbackAction,
    Future<void> Function()? onEnvironmentApplied,
  }) : _onViewportChange = onViewportChange,
       _onFallbackAction = onFallbackAction,
       _onEnvironmentApplied = onEnvironmentApplied;

  final Future<bool> Function(CockpitWorldViewport? viewport)?
  _onViewportChange;
  final CockpitEnvironmentFallbackAction? _onFallbackAction;
  final Future<void> Function()? _onEnvironmentApplied;

  final ValueNotifier<CockpitEnvironmentOverride> _current =
      ValueNotifier<CockpitEnvironmentOverride>(
        CockpitEnvironmentOverride.empty,
      );
  final ValueNotifier<bool> _captureFreezeActive = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _nativeViewportApplied = ValueNotifier<bool>(false);

  int _captureFreezeDepth = 0;
  bool _hasSavedTargetPlatform = false;
  TargetPlatform? _savedTargetPlatform;
  bool _hasSavedDeterministicCursor = false;
  bool _savedDeterministicCursor = false;
  bool _localeBound = false;
  bool _themeModeBound = false;
  bool _localeFallbackApplied = false;
  bool _themeModeFallbackApplied = false;

  @override
  String get id => 'environment';

  /// Reactive environment overrides for collaborative `MaterialApp` binding.
  ValueListenable<CockpitEnvironmentOverride> get listenable => _current;

  /// Current active environment override.
  CockpitEnvironmentOverride get current => _current.value;

  /// True only while a screenshot capture window is active and the active
  /// environment sets `freezeAnimationsOnCapture: true`.
  ValueListenable<bool> get captureFreezeListenable => _captureFreezeActive;

  /// Whether the active viewport override was applied by the native window
  /// resizer. When `false`, [CockpitEnvironmentScope] clips and sizes the
  /// logical viewport instead.
  ValueListenable<bool> get nativeViewportAppliedListenable =>
      _nativeViewportApplied;

  /// Current value of [nativeViewportAppliedListenable].
  bool get nativeViewportApplied => _nativeViewportApplied.value;

  /// Marks `environment.locale` as bound by the application shell.
  void markLocaleBound() {
    _localeBound = true;
  }

  /// Marks `environment.brightness` / `themeMode` as bound by the application
  /// shell.
  void markThemeModeBound() {
    _themeModeBound = true;
  }

  /// Returns the frozen UTC clock when set, otherwise `DateTime.now().toUtc()`.
  DateTime nowUtc() => _current.value.clock ?? DateTime.now().toUtc();

  /// Returns the frozen UTC clock when set, otherwise `DateTime.now()`.
  DateTime now() => _current.value.clock ?? DateTime.now();

  /// Environment fields requested by the active world that could neither be
  /// applied automatically above `MaterialApp`, nor bound collaboratively, nor
  /// handled by a fallback action.
  List<String> get unappliedEnvironmentFields {
    final override = _current.value;
    return List<String>.unmodifiable(<String>[
      if (override.brightness != null &&
          !_themeModeBound &&
          !_themeModeFallbackApplied)
        'brightness',
      if (override.locale != null && !_localeBound && !_localeFallbackApplied)
        'locale',
    ]);
  }

  /// Runs [action] with tickers temporarily frozen if and only if the active
  /// environment sets `freezeAnimationsOnCapture: true`.
  ///
  /// Uses a depth counter so overlapping capture windows restore ticker motion
  /// only after the outermost window finishes.
  Future<T> runWithCaptureFreeze<T>(Future<T> Function() action) async {
    if (_current.value.freezeAnimationsOnCapture != true) {
      return action();
    }
    _captureFreezeDepth += 1;
    _syncCaptureFreeze();
    try {
      return await action();
    } finally {
      _captureFreezeDepth -= 1;
      _syncCaptureFreeze();
    }
  }

  @override
  Future<void> apply(CockpitWorld? world, CockpitWorldAssetStore assets) async {
    final env = world?.environment;
    final next = env == null || env.isEmpty
        ? CockpitEnvironmentOverride.empty
        : CockpitEnvironmentOverride.fromProtocol(env);
    final previous = _current.value;

    final onViewportChange = _onViewportChange;
    if (next.viewport == null) {
      if (onViewportChange != null && previous.viewport != null) {
        await onViewportChange(null);
      }
      _nativeViewportApplied.value = false;
    } else if (onViewportChange != null && next.viewport != previous.viewport) {
      _nativeViewportApplied.value = await onViewportChange(next.viewport);
    } else if (onViewportChange == null) {
      _nativeViewportApplied.value = false;
    }

    var themeModeFallbackApplied = false;
    var localeFallbackApplied = false;
    var themeModeFallbackReverted = false;
    var localeFallbackReverted = false;
    final fallback = _onFallbackAction;
    if (fallback != null) {
      if (env?.brightness != null && !_themeModeBound) {
        themeModeFallbackApplied = await fallback(
          'setThemeMode',
          <String, Object?>{'mode': env!.brightness!},
        );
      } else if (_themeModeFallbackApplied && !_themeModeBound) {
        await fallback('setThemeMode', const <String, Object?>{
          'mode': 'system',
        });
        themeModeFallbackReverted = true;
      }
      if (env?.locale != null && !_localeBound) {
        localeFallbackApplied = await fallback('setLocale', <String, Object?>{
          'locale': env!.locale!,
        });
      } else if (_localeFallbackApplied && !_localeBound) {
        await fallback('setLocale', const <String, Object?>{'locale': null});
        localeFallbackReverted = true;
      }
    }

    _themeModeFallbackApplied = themeModeFallbackApplied;
    _localeFallbackApplied = localeFallbackApplied;
    _syncPlatformOverride(next.platform);
    _syncDeterministicCursor(next.deterministicCursor);
    _current.value = next;
    _syncCaptureFreeze();
    final onEnvironmentApplied = _onEnvironmentApplied;
    if (onEnvironmentApplied != null &&
        (next != previous ||
            themeModeFallbackApplied ||
            localeFallbackApplied ||
            themeModeFallbackReverted ||
            localeFallbackReverted)) {
      await onEnvironmentApplied();
    }
  }

  @override
  List<CockpitWorldRuleState> get ruleStates => const <CockpitWorldRuleState>[];

  @override
  int get unmatchedCount => 0;

  @override
  Future<void> dispose() async {
    final onViewportChange = _onViewportChange;
    final hadViewport = _current.value.viewport != null;
    final fallback = _onFallbackAction;
    final revertTheme = _themeModeFallbackApplied && !_themeModeBound;
    final revertLocale = _localeFallbackApplied && !_localeBound;
    _syncPlatformOverride(null);
    _syncDeterministicCursor(null);
    _localeFallbackApplied = false;
    _themeModeFallbackApplied = false;
    _captureFreezeDepth = 0;
    _captureFreezeActive.value = false;
    _nativeViewportApplied.value = false;
    _current.value = CockpitEnvironmentOverride.empty;
    if (fallback != null) {
      if (revertTheme) {
        try {
          await fallback('setThemeMode', const <String, Object?>{
            'mode': 'system',
          });
        } on Object {
          // Best-effort revert during teardown.
        }
      }
      if (revertLocale) {
        try {
          await fallback('setLocale', const <String, Object?>{'locale': null});
        } on Object {
          // Best-effort revert during teardown.
        }
      }
    }
    if (hadViewport && onViewportChange != null) {
      await onViewportChange(null);
    }
  }

  void _syncPlatformOverride(TargetPlatform? platform) {
    if (platform != null) {
      if (!_hasSavedTargetPlatform) {
        _savedTargetPlatform = debugDefaultTargetPlatformOverride;
        _hasSavedTargetPlatform = true;
      }
      debugDefaultTargetPlatformOverride = platform;
    } else if (_hasSavedTargetPlatform) {
      debugDefaultTargetPlatformOverride = _savedTargetPlatform;
      _savedTargetPlatform = null;
      _hasSavedTargetPlatform = false;
    }
  }

  void _syncDeterministicCursor(bool? enabled) {
    if (enabled != null) {
      if (!_hasSavedDeterministicCursor) {
        _savedDeterministicCursor = EditableText.debugDeterministicCursor;
        _hasSavedDeterministicCursor = true;
      }
      EditableText.debugDeterministicCursor = enabled;
    } else if (_hasSavedDeterministicCursor) {
      EditableText.debugDeterministicCursor = _savedDeterministicCursor;
      _hasSavedDeterministicCursor = false;
    }
  }

  void _syncCaptureFreeze() {
    _captureFreezeActive.value =
        _captureFreezeDepth > 0 &&
        _current.value.freezeAnimationsOnCapture == true;
  }
}

/// Applies [CockpitEnvironmentWorldTransport] `MediaQuery` overrides and
/// capture-scoped `TickerMode` freezing without unmounting the child tree.
class CockpitEnvironmentScope extends StatelessWidget {
  const CockpitEnvironmentScope({
    super.key,
    required this.transport,
    required this.child,
  });

  final CockpitEnvironmentWorldTransport transport;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<CockpitEnvironmentOverride>(
      valueListenable: transport.listenable,
      child: child,
      builder: (context, override, subtree) {
        final base =
            MediaQuery.maybeOf(context) ??
            MediaQueryData.fromView(View.of(context));
        return MediaQuery(
          data: override.hasMediaQueryOverrides
              ? override.applyToMediaQuery(base)
              : base,
          child: ValueListenableBuilder<bool>(
            valueListenable: transport.nativeViewportAppliedListenable,
            child: subtree,
            builder: (context, nativeApplied, viewportChild) {
              final framed = ValueListenableBuilder<bool>(
                valueListenable: transport.captureFreezeListenable,
                child: viewportChild,
                builder: (context, freezeActive, inner) =>
                    TickerMode(enabled: !freezeActive, child: inner!),
              );
              final viewport = override.viewport;
              if (viewport == null || nativeApplied) {
                return framed;
              }
              return Align(
                alignment: Alignment.topLeft,
                child: ClipRect(
                  child: SizedBox(
                    width: viewport.width,
                    height: viewport.height,
                    child: framed,
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }
}
