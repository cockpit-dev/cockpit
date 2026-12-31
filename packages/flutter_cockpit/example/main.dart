import 'package:flutter/material.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';

Future<void> main() async {
  runApp(const CockpitExampleApp());
}

class CockpitExampleApp extends StatefulWidget {
  const CockpitExampleApp({super.key});

  @override
  State<CockpitExampleApp> createState() => _CockpitExampleAppState();
}

class _CockpitExampleAppState extends State<CockpitExampleApp> {
  var _routeName = '/';
  late final _routeExtension = _RouteStateExtension(() => _routeName);

  @override
  void initState() {
    super.initState();
    FlutterCockpit.setCurrentRouteName(_routeName);
  }

  @override
  Widget build(BuildContext context) {
    return FlutterCockpitApp(
      config: FlutterCockpitConfig.production(
        remoteSession: CockpitRemoteSessionConfiguration.resolveFromEnvironment(
          fallback: const CockpitRemoteSessionConfiguration(
            enabled: true,
            host: '127.0.0.1',
            port: 47331,
          ),
        ),
        extensions: <CockpitAppExtension>[_routeExtension],
      ),
      child: MaterialApp(
        navigatorObservers: <NavigatorObserver>[
          FlutterCockpit.navigatorObserver,
        ],
        home: Scaffold(
          appBar: AppBar(title: const Text('Cockpit runtime example')),
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text('Current route: $_routeName'),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () {
                    setState(() {
                      _routeName = _routeName == '/' ? '/settings' : '/';
                      FlutterCockpit.setCurrentRouteName(_routeName);
                    });
                  },
                  child: const Text('Toggle route signal'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final class _RouteStateExtension extends CockpitAppExtension {
  const _RouteStateExtension(this._readRoute);

  final String Function() _readRoute;

  @override
  String get id => 'example.route';

  @override
  List<CockpitStateContributor> get stateContributors =>
      <CockpitStateContributor>[_RouteStateContributor(_readRoute)];
}

final class _RouteStateContributor extends CockpitStateContributor {
  const _RouteStateContributor(this._readRoute);

  final String Function() _readRoute;

  @override
  String get namespace => 'route';

  @override
  String get description => 'Current route name for the example app.';

  @override
  Map<String, Object?> read(CockpitControlContext context) => <String, Object?>{
    'current': _readRoute(),
  };
}
