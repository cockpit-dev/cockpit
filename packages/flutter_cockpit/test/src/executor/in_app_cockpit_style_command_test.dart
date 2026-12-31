import 'package:flutter/material.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'inspectStyle collects bounded snapshot and supports locator scoping',
    (tester) async {
      await tester.pumpWidget(
        CockpitSurface(
          routeName: '/style',
          child: MaterialApp(
            home: Scaffold(
              body: Column(
                children: <Widget>[
                  Container(
                    key: const ValueKey<String>('card'),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF112233),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Text(
                      'Styled title',
                      key: ValueKey<String>('title'),
                      style: TextStyle(fontSize: 18, color: Color(0xFFABCDEF)),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final surface = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final executor = InAppCockpitCommandExecutor(
        registry: surface.registry,
        rootContextProvider: () => surface.context,
        postActionSettler: tester.pump,
        waitTickHandler: tester.pump,
      );

      final capabilities = await executor.describeCapabilities();
      expect(
        capabilities.supportedCommands,
        containsAll(<CockpitCommandType>[
          CockpitCommandType.inspectStyle,
          CockpitCommandType.assertStyle,
        ]),
      );

      final fullResult = await executor.execute(
        CockpitCommand(
          commandId: 'inspect-all',
          commandType: CockpitCommandType.inspectStyle,
          parameters: const <String, Object?>{'maxNodes': 4},
        ),
      );
      expect(fullResult.success, isTrue);
      final snapshot = CockpitStyleSnapshot.fromJson(fullResult.snapshot);
      expect(snapshot.nodes, isNotEmpty);
      expect(snapshot.truncated, isTrue);

      final scopedResult = await executor.execute(
        CockpitCommand(
          commandId: 'inspect-card',
          commandType: CockpitCommandType.inspectStyle,
          locator: const CockpitLocator(key: 'card'),
          parameters: const <String, Object?>{'maxNodes': 50},
        ),
      );
      expect(scopedResult.success, isTrue);
      final scoped = CockpitStyleSnapshot.fromJson(scopedResult.snapshot);
      expect(scoped.nodes, isNotEmpty);
      expect(scoped.nodes.first.key, 'card');

      final invalidMax = await executor.execute(
        CockpitCommand(
          commandId: 'inspect-invalid',
          commandType: CockpitCommandType.inspectStyle,
          parameters: const <String, Object?>{'maxNodes': 0},
        ),
      );
      expect(invalidMax.success, isFalse);
      expect(invalidMax.error?.code, 'invalidParameters');
    },
  );

  testWidgets(
    'inspectStyle scoped to an offset child reports global viewport bounds',
    (tester) async {
      const targetKey = ValueKey<String>('offset-card');
      await tester.pumpWidget(
        CockpitSurface(
          routeName: '/style-offset',
          child: MaterialApp(
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.only(left: 72, top: 96),
                child: Container(
                  key: targetKey,
                  width: 120,
                  height: 48,
                  color: const Color(0xFF334455),
                  child: const Text('Offset'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final surface = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final executor = InAppCockpitCommandExecutor(
        registry: surface.registry,
        rootContextProvider: () => surface.context,
        postActionSettler: tester.pump,
        waitTickHandler: tester.pump,
      );
      final renderBox = tester.renderObject<RenderBox>(find.byKey(targetKey));
      final surfaceBox = tester.renderObject<RenderBox>(
        find.byType(CockpitSurface),
      );
      final expectedOffset = renderBox.localToGlobal(
        Offset.zero,
        ancestor: surfaceBox,
      );

      final result = await executor.execute(
        CockpitCommand(
          commandId: 'inspect-offset',
          commandType: CockpitCommandType.inspectStyle,
          locator: const CockpitLocator(key: 'offset-card'),
        ),
      );
      expect(result.success, isTrue, reason: result.error?.message);
      final snapshot = CockpitStyleSnapshot.fromJson(result.snapshot);
      expect(snapshot.nodes, isNotEmpty);
      final rootNode = snapshot.nodes.first;
      expect(rootNode.rect.x, expectedOffset.dx);
      expect(rootNode.rect.y, expectedOffset.dy);
      expect(rootNode.rect.x, greaterThan(0));
      expect(rootNode.rect.y, greaterThan(0));
    },
  );

  testWidgets('assertStyle passes on match and returns structured mismatches', (
    tester,
  ) async {
    await tester.pumpWidget(
      CockpitSurface(
        routeName: '/style',
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: Container(
                key: const ValueKey<String>('card'),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0xFF112233),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Text(
                  'Cockpit heading',
                  key: ValueKey<String>('heading'),
                  style: TextStyle(fontSize: 20, color: Color(0xFFEEEEEE)),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final surface = tester.state<CockpitSurfaceState>(
      find.byType(CockpitSurface),
    );
    final executor = InAppCockpitCommandExecutor(
      registry: surface.registry,
      rootContextProvider: () => surface.context,
      postActionSettler: tester.pump,
      waitTickHandler: tester.pump,
    );

    final pass = await executor.execute(
      CockpitCommand(
        commandId: 'assert-pass',
        commandType: CockpitCommandType.assertStyle,
        locator: const CockpitLocator(key: 'heading'),
        parameters: const <String, Object?>{
          'style': <String, Object?>{'fontSize': 20, 'color': '#ffeeeeee'},
        },
      ),
    );
    expect(pass.success, isTrue);
    expect(pass.actionResult?['matched'], isTrue);
    expect(pass.actionResult?['mismatches'], isEmpty);

    final fail = await executor.execute(
      CockpitCommand(
        commandId: 'assert-fail',
        commandType: CockpitCommandType.assertStyle,
        locator: const CockpitLocator(key: 'card'),
        parameters: const <String, Object?>{
          'style': <String, Object?>{
            'backgroundColor': '#FF000000',
            'borderRadius': 4,
          },
        },
      ),
    );
    expect(fail.success, isFalse);
    expect(fail.error?.code, CockpitCommandError.assertionFailedCode);
    expect(fail.error?.message, contains('backgroundColor'));
    expect(fail.error?.message, contains('borderRadius'));
    final mismatches = fail.error?.details['mismatches'] as List<Object?>;
    expect(mismatches, hasLength(2));
    expect(fail.snapshot?['node'], isA<Map<Object?, Object?>>());
  });
}
