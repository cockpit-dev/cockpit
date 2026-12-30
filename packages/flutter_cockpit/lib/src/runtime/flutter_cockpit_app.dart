import 'package:flutter/widgets.dart';

import '../extensions/cockpit_app_extension.dart';
import '../world/cockpit_fixtures_world_transport.dart';
import 'flutter_cockpit.dart';
import 'flutter_cockpit_config.dart';
import 'flutter_cockpit_root.dart';

final class FlutterCockpitApp extends StatefulWidget {
  const FlutterCockpitApp({
    required this.child,
    this.config = const FlutterCockpitConfig.production(),
    this.ownsRuntime = false,
    this.rootKey,
    this.appStateProvider,
    this.appActions,
    this.extensions,
    this.worldFixtures,
    super.key,
  });

  final Widget child;
  final FlutterCockpitConfig config;
  final bool ownsRuntime;

  /// Key forwarded to the mounted [FlutterCockpitRoot].
  ///
  /// Development-only test harnesses can use this to obtain the live root
  /// controller without relying on a broad widget-tree lookup.
  final GlobalKey<FlutterCockpitRootState>? rootKey;

  /// App-authored state forwarded to [FlutterCockpitRoot.appStateProvider].
  final Map<String, Object?> Function(BuildContext context)? appStateProvider;

  /// App-registered actions forwarded to [FlutterCockpitRoot.appActions].
  final Map<String, CockpitAppAction>? appActions;

  /// Optional RFC-05 extensions overriding [config]'s extension list.
  final List<CockpitAppExtension>? extensions;

  /// Optional L4 fixture handlers overriding [config]'s fixture list.
  final List<CockpitWorldFixtureHandler>? worldFixtures;

  @override
  State<FlutterCockpitApp> createState() => _FlutterCockpitAppState();
}

final class _FlutterCockpitAppState extends State<FlutterCockpitApp> {
  FlutterCockpitConfig _effectiveConfigFor(FlutterCockpitApp target) =>
      target.extensions == null && target.worldFixtures == null
      ? target.config
      : target.config.copyWith(
          extensions: target.extensions,
          worldFixtures: target.worldFixtures,
        );

  @override
  void initState() {
    super.initState();
    FlutterCockpit.bootstrap(_effectiveConfigFor(widget));
  }

  @override
  void didUpdateWidget(covariant FlutterCockpitApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextConfig = _effectiveConfigFor(widget);
    if (_effectiveConfigFor(oldWidget) != nextConfig) {
      FlutterCockpit.binding.updateConfiguration(
        nextConfig.toRuntimeConfiguration(),
      );
    }
  }

  @override
  void dispose() {
    if (widget.ownsRuntime) {
      FlutterCockpit.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FlutterCockpitRoot(
      key: widget.rootKey,
      appStateProvider: widget.appStateProvider,
      appActions: widget.appActions,
      child: widget.child,
    );
  }
}
