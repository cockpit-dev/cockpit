import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';

/// Reads the standard app settings every Flutter app already publishes
/// through its widget tree, so `describeApp` answers locale, theme, and
/// layout questions even when the application wires no [appStateProvider].
///
/// The walk starts at the [FlutterCockpitRoot] element, which usually sits
/// above the application's `MaterialApp` or `CupertinoApp`, and descends until
/// it has seen the first (outermost, application-level) `Localizations` and
/// `Theme` (or `CupertinoTheme`). Enclosing `MediaQuery` and inherited themes
/// are read via non-registering `getInheritedWidgetOfExactType` lookups so
/// command-time inspection outside `build()` never attaches inherited
/// dependencies to the root element.
Map<String, Object?> cockpitDerivedAppState(Element rootElement) {
  Locale? locale;
  ThemeData? theme;
  CupertinoThemeData? cupertinoTheme;
  MediaQueryData? subtreeMediaQuery;

  var visited = 0;
  void visit(Element element) {
    if (locale != null && theme != null) return;
    if (visited >= _maximumVisitedElements) return;
    visited += 1;
    final widget = element.widget;
    if (widget is Localizations) {
      locale ??= widget.locale;
    } else if (widget is Theme) {
      theme ??= widget.data;
    } else if (widget is CupertinoTheme) {
      cupertinoTheme ??= widget.data;
    } else if (widget is MediaQuery) {
      subtreeMediaQuery ??= widget.data;
    }
    element.visitChildren(visit);
  }

  rootElement.visitChildren(visit);

  final mediaQuery =
      rootElement.getInheritedWidgetOfExactType<MediaQuery>()?.data ??
      subtreeMediaQuery;
  cupertinoTheme ??= rootElement
      .getInheritedWidgetOfExactType<InheritedCupertinoTheme>()
      ?.theme
      .data;
  if (locale == null || theme == null) {
    rootElement.visitAncestorElements((ancestor) {
      final widget = ancestor.widget;
      if (widget is Localizations) {
        locale ??= widget.locale;
      } else if (widget is Theme) {
        theme ??= widget.data;
      } else if (widget is CupertinoTheme) {
        cupertinoTheme ??= widget.data;
      }
      return locale == null || theme == null;
    });
  }

  final effectiveTheme = theme;
  final effectiveCupertinoTheme = effectiveTheme == null
      ? cupertinoTheme
      : null;
  final brightness =
      effectiveTheme?.brightness ??
      effectiveCupertinoTheme?.brightness ??
      (effectiveCupertinoTheme != null ? mediaQuery?.platformBrightness : null);
  final primaryColor = effectiveTheme != null
      ? effectiveTheme.colorScheme.primary
      : effectiveCupertinoTheme != null
      ? _resolveCupertinoColor(effectiveCupertinoTheme.primaryColor, brightness)
      : null;
  final platform = effectiveTheme != null
      ? effectiveTheme.platform
      : effectiveCupertinoTheme != null
      ? defaultTargetPlatform
      : null;

  return <String, Object?>{
    if (locale case final value?) 'locale': value.toString(),
    if (brightness case final value?) 'brightness': value.name,
    if (primaryColor case final value?) 'themeColor': _themeColorHex(value),
    if (platform case final value?) 'platform': value.name,
    if (mediaQuery case final value?) 'textScale': value.textScaler.scale(1.0),
  };
}

const int _maximumVisitedElements = 2000;

Color _resolveCupertinoColor(Color color, Brightness? brightness) {
  if (color is! CupertinoDynamicColor) {
    return color;
  }
  return brightness == Brightness.dark ? color.darkColor : color.color;
}

String _themeColorHex(Color color) {
  final rgb = (color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0');
  return '#${rgb.toUpperCase()}';
}
