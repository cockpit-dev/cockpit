import 'package:flutter/material.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit_test/flutter_cockpit_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  testWidgets(
    'runCockpitWidgetTest succeeds under pure TestWidgetsFlutterBinding',
    (flutterTester) async {
      expect(
        WidgetsBinding.instance,
        isNot(isA<IntegrationTestWidgetsFlutterBinding>()),
      );
      final tearDowns = <Future<void> Function()>[];
      await runCockpitWidgetTest(
        flutterTester,
        registerTearDown: tearDowns.add,
        app: () => const MaterialApp(home: Scaffold(body: Text('Pure Test'))),
        body: (cockpit) async {
          await cockpit.expectVisible('Pure Test');
        },
      );
      for (final cleanup in tearDowns.reversed) {
        await cleanup();
      }
      expect(FlutterCockpit.isInitialized, isFalse);
    },
  );
}
