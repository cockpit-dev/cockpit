import 'package:flutter/widgets.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';

import 'cockpit_bootstrap.dart';

Future<void> main() async {
  CockpitWidgetsFlutterBinding.ensureInitialized();
  await ensureCockpitDemoInitialized();
  runApp(buildCockpitDemoDevelopmentApp());
}
