import 'package:cockpit_demo/src/data/cockpit_demo_database.dart';
import 'package:cockpit_demo_dev/cockpit_demo_extension.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';

import 'cockpit_bootstrap.dart';

Future<void> main() async {
  CockpitWidgetsFlutterBinding.ensureInitialized();
  final database = CockpitDemoDatabase.local();
  final navigatorKey = GlobalKey<NavigatorState>();
  final liveFeedUri = resolveCockpitDemoLiveFeedUri();
  final extension = CockpitDemoExtension(
    database: database,
    navigatorKey: navigatorKey,
    nowProvider: () => FlutterCockpit.isInitialized
        ? FlutterCockpit.binding.environmentWorldTransport.now()
        : DateTime.now(),
    liveFeedUri: liveFeedUri,
  );
  await ensureCockpitDemoInitialized(
    database: database,
    navigatorKey: navigatorKey,
    extension: extension,
  );
  runApp(
    buildCockpitDemoDevelopmentApp(
      database: database,
      navigatorKey: navigatorKey,
      extension: extension,
      liveFeedUri: liveFeedUri,
    ),
  );
}
