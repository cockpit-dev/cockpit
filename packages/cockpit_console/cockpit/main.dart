import 'package:cockpit_console/i18n/console_localization.dart';
import 'package:cockpit_console/i18n/strings.g.dart';
import 'package:flutter/widgets.dart';

import 'cockpit_bootstrap.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeConsoleLocalization(locale: AppLocale.en);
  runApp(buildCockpitConsoleDevelopmentApp());
}
