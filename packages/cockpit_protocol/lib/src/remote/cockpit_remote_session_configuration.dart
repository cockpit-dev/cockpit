import '../foundation/cockpit_json_read.dart';

final class CockpitRemoteSessionConfiguration {
  /// Creates a CockpitRemoteSessionConfiguration.
  const CockpitRemoteSessionConfiguration({
    required this.enabled,
    this.autoStart = true,
    this.host = '127.0.0.1',
    this.port = 47331,
    this.routePrefix = '',
    this.launchId = '',
    this.authToken = '',
    this.allowedOrigin,
  });

  final bool enabled;
  final bool autoStart;
  final String host;
  final int port;
  final String routePrefix;
  final String launchId;
  final String authToken;
  final String? allowedOrigin;

  static const String _defaultHost = '127.0.0.1';
  static const int _defaultPort = 47331;
  static const String _defaultRoutePrefix = '';
  static const String _enabledDefine = 'FLUTTER_COCKPIT_REMOTE_ENABLED';
  static const String _hostDefine = 'FLUTTER_COCKPIT_REMOTE_HOST';
  static const String _portDefine = 'FLUTTER_COCKPIT_REMOTE_PORT';
  static const String _routePrefixDefine =
      'FLUTTER_COCKPIT_REMOTE_ROUTE_PREFIX';
  static const String _launchIdDefine = 'FLUTTER_COCKPIT_REMOTE_LAUNCH_ID';
  static const String _authTokenDefine = 'FLUTTER_COCKPIT_REMOTE_AUTH_TOKEN';
  static const String _allowedOriginDefine =
      'FLUTTER_COCKPIT_REMOTE_ALLOWED_ORIGIN';

  Uri get baseUri =>
      Uri(scheme: 'http', host: host, port: port, path: _normalizedRoutePrefix);

  String get normalizedRoutePrefix => _normalizedRoutePrefix;

  String get _normalizedRoutePrefix {
    if (routePrefix.isEmpty || routePrefix == '/') {
      return '';
    }

    final withLeadingSlash = routePrefix.startsWith('/')
        ? routePrefix
        : '/$routePrefix';
    return withLeadingSlash.endsWith('/')
        ? withLeadingSlash.substring(0, withLeadingSlash.length - 1)
        : withLeadingSlash;
  }

  /// Encodes this CockpitRemoteSessionConfiguration as a public JSON object.
  Map<String, Object?> toJson() => _toJson(includeAuthToken: false);

  /// Encodes owner-only runtime state, including the authentication token.
  Map<String, Object?> toPrivateJson() => _toJson(includeAuthToken: true);

  Map<String, Object?> _toJson({required bool includeAuthToken}) =>
      <String, Object?>{
        'enabled': enabled,
        'autoStart': autoStart,
        'host': host,
        'port': port,
        'routePrefix': routePrefix,
        if (launchId.isNotEmpty) 'launchId': launchId,
        if (includeAuthToken && authToken.isNotEmpty) 'authToken': authToken,
        if (allowedOrigin != null) 'allowedOrigin': allowedOrigin,
      };

  /// Decodes a CockpitRemoteSessionConfiguration from a JSON object.
  factory CockpitRemoteSessionConfiguration.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    return CockpitRemoteSessionConfiguration(
      enabled:
          cockpitReadOptionalBool(json['enabled'], '$path.enabled') ?? false,
      autoStart:
          cockpitReadOptionalBool(json['autoStart'], '$path.autoStart') ?? true,
      host:
          cockpitReadOptionalString(json['host'], '$path.host') ?? _defaultHost,
      port: cockpitReadOptionalInt(json['port'], '$path.port') ?? _defaultPort,
      routePrefix:
          cockpitReadOptionalString(json['routePrefix'], '$path.routePrefix') ??
          _defaultRoutePrefix,
      launchId:
          cockpitReadOptionalString(json['launchId'], '$path.launchId') ?? '',
      authToken:
          cockpitReadOptionalString(json['authToken'], '$path.authToken') ?? '',
      allowedOrigin: cockpitReadOptionalString(
        json['allowedOrigin'],
        '$path.allowedOrigin',
      ),
    );
  }

  static CockpitRemoteSessionConfiguration? resolve({
    CockpitRemoteSessionConfiguration? fallback,
    Map<String, String> defines = const <String, String>{},
  }) {
    final hasAnyOverrides =
        defines.containsKey(_enabledDefine) ||
        defines.containsKey(_hostDefine) ||
        defines.containsKey(_portDefine) ||
        defines.containsKey(_routePrefixDefine) ||
        defines.containsKey(_launchIdDefine) ||
        defines.containsKey(_authTokenDefine) ||
        defines.containsKey(_allowedOriginDefine);
    if (!hasAnyOverrides) {
      return fallback;
    }

    final enabled = _parseBool(defines[_enabledDefine]) ?? fallback?.enabled;
    if (fallback == null && enabled != true) {
      return null;
    }

    return CockpitRemoteSessionConfiguration(
      enabled: enabled ?? false,
      autoStart: fallback?.autoStart ?? true,
      host: _readString(defines[_hostDefine]) ?? fallback?.host ?? _defaultHost,
      port: _readInt(defines[_portDefine]) ?? fallback?.port ?? _defaultPort,
      routePrefix:
          _readString(defines[_routePrefixDefine]) ??
          fallback?.routePrefix ??
          _defaultRoutePrefix,
      launchId:
          _readString(defines[_launchIdDefine]) ?? fallback?.launchId ?? '',
      authToken:
          _readString(defines[_authTokenDefine]) ?? fallback?.authToken ?? '',
      allowedOrigin:
          _readString(defines[_allowedOriginDefine]) ?? fallback?.allowedOrigin,
    );
  }

  static CockpitRemoteSessionConfiguration? resolveFromEnvironment({
    CockpitRemoteSessionConfiguration? fallback,
  }) {
    return resolve(fallback: fallback, defines: _currentDartDefines());
  }

  static Map<String, String> _currentDartDefines() {
    final values = <String, String>{
      _enabledDefine: const String.fromEnvironment(_enabledDefine),
      _hostDefine: const String.fromEnvironment(_hostDefine),
      _portDefine: const String.fromEnvironment(_portDefine),
      _routePrefixDefine: const String.fromEnvironment(_routePrefixDefine),
      _launchIdDefine: const String.fromEnvironment(_launchIdDefine),
      _authTokenDefine: const String.fromEnvironment(_authTokenDefine),
      _allowedOriginDefine: const String.fromEnvironment(_allowedOriginDefine),
    };
    values.removeWhere((_, value) => value.isEmpty);
    return values;
  }

  static bool? _parseBool(String? value) {
    final normalized = _readString(value)?.toLowerCase();
    if (normalized == null) {
      return null;
    }
    if (normalized == 'true') {
      return true;
    }
    if (normalized == 'false') {
      return false;
    }
    return null;
  }

  static int? _readInt(String? value) {
    final normalized = _readString(value);
    if (normalized == null) {
      return null;
    }
    return int.tryParse(normalized);
  }

  static String? _readString(String? value) {
    if (value == null || value.isEmpty) {
      return null;
    }
    return value;
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitRemoteSessionConfiguration &&
            other.enabled == enabled &&
            other.autoStart == autoStart &&
            other.host == host &&
            other.port == port &&
            other.routePrefix == routePrefix &&
            other.launchId == launchId &&
            other.authToken == authToken &&
            other.allowedOrigin == allowedOrigin;
  }

  @override
  int get hashCode => Object.hash(
    enabled,
    autoStart,
    host,
    port,
    routePrefix,
    launchId,
    authToken,
    allowedOrigin,
  );
}
