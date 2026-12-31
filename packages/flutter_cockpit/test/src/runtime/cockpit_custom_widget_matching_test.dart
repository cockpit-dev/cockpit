import 'package:flutter/material.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(FlutterCockpit.dispose);

  Future<({FlutterCockpitRootState root, InAppCockpitCommandExecutor executor})>
  pumpApp(
    WidgetTester tester,
    Widget body, {
    List<CockpitWidgetAdapter> widgetAdapters = const <CockpitWidgetAdapter>[],
  }) async {
    FlutterCockpit.initialize(
      const FlutterCockpitConfiguration(initialRouteName: '/'),
    );
    final dispose = widgetAdapters.isEmpty
        ? null
        : FlutterCockpit.registerExtension(
            _AdapterTestExtension(widgetAdapters),
          );
    addTearDown(() => dispose?.call());

    final rootKey = GlobalKey<FlutterCockpitRootState>();
    await tester.pumpWidget(
      FlutterCockpitRoot(
        key: rootKey,
        child: MaterialApp(
          navigatorObservers: [FlutterCockpit.navigatorObserver],
          home: Scaffold(body: body),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final root = rootKey.currentState!;
    return (root: root, executor: root.createCommandExecutor());
  }

  testWidgets(
    'discovers and operates Semantics-wrapped BrandSwitch, BrandRadio, and BrandSlider',
    (tester) async {
      var darkMode = false;
      var selectedSpeed = 'standard';
      var volume = 40;

      final app = await pumpApp(
        tester,
        StatefulBuilder(
          builder: (context, setState) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Semantics(
                toggled: darkMode,
                label: 'Dark mode',
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (_) => setState(() => darkMode = !darkMode),
                  child: SizedBox(
                    width: 64,
                    height: 36,
                    child: CustomPaint(painter: _BoxPainter(darkMode)),
                  ),
                ),
              ),
              Semantics(
                inMutuallyExclusiveGroup: true,
                checked: selectedSpeed == 'express',
                label: 'Express',
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() => selectedSpeed = 'express'),
                  child: const SizedBox(
                    width: 120,
                    height: 36,
                    child: Center(child: Text('Express')),
                  ),
                ),
              ),
              Semantics(
                slider: true,
                value: '$volume%',
                label: 'Volume',
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragUpdate: (details) {
                    setState(
                      () => volume = (volume + details.delta.dx.round()).clamp(
                        0,
                        100,
                      ),
                    );
                  },
                  child: const SizedBox(
                    width: 180,
                    height: 36,
                    child: ColoredBox(color: Colors.blueGrey),
                  ),
                ),
              ),
            ],
          ),
        ),
      );

      final switchTap = await app.executor.execute(
        CockpitCommand(
          commandId: 'toggle-dark',
          commandType: CockpitCommandType.tap,
          locator: CockpitSelector.parse('switch["Dark mode"]'),
        ),
      );
      expect(switchTap.success, isTrue, reason: switchTap.error?.message);
      await tester.pumpAndSettle();
      expect(darkMode, isTrue);

      final radioTap = await app.executor.execute(
        CockpitCommand(
          commandId: 'pick-express',
          commandType: CockpitCommandType.tap,
          locator: CockpitSelector.parse('radio["Express"]'),
        ),
      );
      expect(radioTap.success, isTrue, reason: radioTap.error?.message);
      await tester.pumpAndSettle();
      expect(selectedSpeed, 'express');

      final snapshot = app.root.snapshot();
      final sliderTarget = snapshot.visibleTargets.firstWhere(
        (target) => target.role == 'slider',
      );
      expect(sliderTarget.text, 'Volume');
      expect(sliderTarget.control?.value, '40%');
      expect(sliderTarget.supportedCommands, contains(CockpitCommandType.drag));

      final switchTarget = snapshot.visibleTargets.firstWhere(
        (target) => target.role == 'switch',
      );
      expect(switchTarget.control?.checked, CockpitCheckState.on);
    },
  );

  testWidgets('discovers and taps Listener(onPointerDown/Up) pill control', (
    tester,
  ) async {
    var downCount = 0;
    var upCount = 0;

    final app = await pumpApp(
      tester,
      Center(
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (_) => downCount += 1,
          onPointerUp: (_) => upCount += 1,
          child: const SizedBox(
            width: 140,
            height: 44,
            child: Center(child: Text('Fast Buy')),
          ),
        ),
      ),
    );

    final tap = await app.executor.execute(
      CockpitCommand(
        commandId: 'tap-fast-buy',
        commandType: CockpitCommandType.tap,
        locator: CockpitSelector.parse('btn["Fast Buy"]'),
      ),
    );
    expect(tap.success, isTrue, reason: tap.error?.message);
    expect(downCount, 1);
    expect(upCount, 1);
  });

  testWidgets(
    'associates external sibling label with single input without leaking across multi-input Column',
    (tester) async {
      final phoneController = TextEditingController();
      final firstController = TextEditingController();
      final secondController = TextEditingController();
      addTearDown(phoneController.dispose);
      addTearDown(firstController.dispose);
      addTearDown(secondController.dispose);

      final app = await pumpApp(
        tester,
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Text('Phone number'),
                Container(
                  width: 240,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: TextField(
                    key: const ValueKey<String>('phone-field'),
                    controller: phoneController,
                    decoration: const InputDecoration(border: InputBorder.none),
                  ),
                ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Text('First item'),
                TextField(
                  key: const ValueKey<String>('first-field'),
                  controller: firstController,
                  decoration: const InputDecoration(border: InputBorder.none),
                ),
                TextField(
                  key: const ValueKey<String>('second-field'),
                  controller: secondController,
                  decoration: const InputDecoration(border: InputBorder.none),
                ),
              ],
            ),
          ],
        ),
      );

      final typeResult = await app.executor.execute(
        CockpitCommand(
          commandId: 'type-phone',
          commandType: CockpitCommandType.enterText,
          locator: CockpitSelector.parse('input["Phone number"]'),
          parameters: const <String, Object?>{'text': '555-0199'},
        ),
      );
      expect(typeResult.success, isTrue, reason: typeResult.error?.message);
      expect(phoneController.text, '555-0199');

      final snapshot = app.root.snapshot();
      final leakedTargets = snapshot.visibleTargets.where(
        (target) =>
            target.supportedCommands.contains(CockpitCommandType.enterText) &&
            (target.text == 'First item' ||
                target.textParts.contains('First item')),
      );
      expect(leakedTargets, isEmpty);
    },
  );

  testWidgets(
    'promotes key and suffix-inferred role from tight custom widget owner without Semantics',
    (tester) async {
      var compact = false;

      final app = await pumpApp(
        tester,
        StatefulBuilder(
          builder: (context, setState) => Center(
            child: BrandSwitch(
              key: const ValueKey<String>('compact-toggle'),
              onToggle: () => setState(() => compact = !compact),
              label: 'Compact',
            ),
          ),
        ),
      );

      final byKey = await app.executor.execute(
        CockpitCommand(
          commandId: 'tap-by-key',
          commandType: CockpitCommandType.tap,
          locator: CockpitSelector.parse('@compact-toggle'),
        ),
      );
      expect(byKey.success, isTrue, reason: byKey.error?.message);
      expect(compact, isTrue);

      final byRole = await app.executor.execute(
        CockpitCommand(
          commandId: 'tap-by-role',
          commandType: CockpitCommandType.tap,
          locator: CockpitSelector.parse('switch["Compact"]'),
        ),
      );
      expect(byRole.success, isTrue, reason: byRole.error?.message);
      expect(compact, isFalse);
    },
  );

  testWidgets(
    'supports CockpitTargetMeta for icon-only buttons, semantic steppers, and container scopes',
    (tester) async {
      var closed = false;
      var quantity = 2;
      var confirmed = false;

      final app = await pumpApp(
        tester,
        StatefulBuilder(
          builder: (context, setState) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              CockpitTargetMeta(
                id: 'close-icon',
                role: 'button',
                label: 'Close panel',
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() => closed = true),
                  child: const SizedBox(
                    width: 40,
                    height: 40,
                    child: Icon(Icons.close),
                  ),
                ),
              ),
              CockpitTargetMeta(
                id: 'qty-stepper',
                role: 'slider',
                label: 'Quantity',
                value: quantity,
                onIncrease: () => setState(() => quantity += 1),
                onDecrease: () => setState(() => quantity -= 1),
                child: SizedBox(
                  width: 120,
                  height: 36,
                  child: Center(child: Text('$quantity')),
                ),
              ),
              CockpitTargetMeta(
                role: 'dialog',
                label: 'Confirm trade',
                child: Container(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    children: <Widget>[
                      const Text('Confirm trade'),
                      FilledButton(
                        onPressed: () => setState(() => confirmed = true),
                        child: const Text('Confirm'),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );

      final closeResult = await app.executor.execute(
        CockpitCommand(
          commandId: 'close',
          commandType: CockpitCommandType.tap,
          locator: CockpitSelector.parse('#close-icon'),
        ),
      );
      expect(closeResult.success, isTrue, reason: closeResult.error?.message);
      expect(closed, isTrue);

      final incResult = await app.executor.execute(
        CockpitCommand(
          commandId: 'inc-qty',
          commandType: CockpitCommandType.increase,
          locator: CockpitSelector.parse('slider["Quantity"]'),
        ),
      );
      expect(incResult.success, isTrue, reason: incResult.error?.message);
      await tester.pumpAndSettle();
      expect(quantity, 3);

      final decResult = await app.executor.execute(
        CockpitCommand(
          commandId: 'dec-qty',
          commandType: CockpitCommandType.decrease,
          locator: CockpitSelector.parse('#qty-stepper'),
        ),
      );
      expect(decResult.success, isTrue, reason: decResult.error?.message);
      await tester.pumpAndSettle();
      expect(quantity, 2);

      final confirmResult = await app.executor.execute(
        CockpitCommand(
          commandId: 'confirm',
          commandType: CockpitCommandType.tap,
          locator: CockpitSelector.parse('dialog >> btn["Confirm"]'),
        ),
      );
      expect(
        confirmResult.success,
        isTrue,
        reason: confirmResult.error?.message,
      );
      expect(confirmed, isTrue);
    },
  );

  testWidgets(
    'preserves owner typeName alongside role and forwards resolved virtual target cockpitId',
    (tester) async {
      final receivedIds = <String?>[];
      final app = await pumpApp(
        tester,
        const Center(
          child: SizedBox(
            width: 240,
            height: 120,
            child: TodoProgressChart(
              key: ValueKey<String>('todo-progress-chart'),
            ),
          ),
        ),
        widgetAdapters: <CockpitWidgetAdapter>[
          _TodoProgressChartAdapter(onPerformId: receivedIds.add),
        ],
      );

      final snapshot = app.root.snapshot();
      final ownerTarget = snapshot.visibleTargets.firstWhere(
        (target) => target.keyValue == 'todo-progress-chart',
      );
      expect(ownerTarget.typeName, 'TodoProgressChart');
      expect(ownerTarget.role, 'TodoProgressChart');

      final byRoleAndText = await app.executor.execute(
        CockpitCommand(
          commandId: 'tap-urgent-role',
          commandType: CockpitCommandType.tap,
          locator: CockpitSelector.parse(
            '[role="chartBar"]["urgent priority bar"]',
          ),
        ),
      );
      expect(
        byRoleAndText.success,
        isTrue,
        reason: byRoleAndText.error?.message,
      );

      final byContainsText = await app.executor.execute(
        CockpitCommand(
          commandId: 'tap-urgent-text',
          commandType: CockpitCommandType.tap,
          locator: CockpitSelector.parse('*"urgent priority bar"'),
        ),
      );
      expect(
        byContainsText.success,
        isTrue,
        reason: byContainsText.error?.message,
      );

      expect(receivedIds, <String?>[
        'todo-progress-chart-bar-urgent',
        'todo-progress-chart-bar-urgent',
      ]);
    },
  );
}

final class BrandSwitch extends StatelessWidget {
  const BrandSwitch({super.key, required this.onToggle, required this.label});

  final VoidCallback onToggle;
  final String label;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onToggle,
      child: SizedBox(
        width: 120,
        height: 40,
        child: Center(child: Text(label)),
      ),
    );
  }
}

final class TodoProgressChart extends StatelessWidget {
  const TodoProgressChart({super.key});

  @override
  Widget build(BuildContext context) =>
      const CustomPaint(painter: _BoxPainter(true));
}

final class _BoxPainter extends CustomPainter {
  const _BoxPainter(this.active);

  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = active ? Colors.green : Colors.grey,
    );
  }

  @override
  bool shouldRepaint(covariant _BoxPainter oldDelegate) =>
      oldDelegate.active != active;
}

final class _AdapterTestExtension extends CockpitAppExtension {
  const _AdapterTestExtension(this._adapters);

  final List<CockpitWidgetAdapter> _adapters;

  @override
  String get id => 'test.custom_widgets';

  @override
  List<CockpitWidgetAdapter> get widgetAdapters => _adapters;
}

final class _TodoProgressChartAdapter extends CockpitWidgetAdapter {
  const _TodoProgressChartAdapter({required this.onPerformId});

  final void Function(String? cockpitId) onPerformId;

  @override
  String get id => 'todoProgressChart';

  @override
  bool matches(Element element) => element.widget is TodoProgressChart;

  @override
  CockpitWidgetInspection? inspect(
    Element element,
    CockpitWidgetAdapterContext context,
  ) {
    return CockpitWidgetInspection(
      role: 'TodoProgressChart',
      label: 'Todo progress chart',
      supportedCommands: const <CockpitCommandType>{CockpitCommandType.tap},
      virtualTargets: <CockpitWidgetVirtualTarget>[
        CockpitWidgetVirtualTarget(
          id: 'todo-progress-chart-bar-urgent',
          bounds: const Rect.fromLTWH(0, 0, 80, 120),
          label: 'urgent priority bar',
          role: 'chartBar',
          value: 'urgent priority bar',
          supportedCommands: const <CockpitCommandType>{CockpitCommandType.tap},
        ),
      ],
    );
  }

  @override
  Future<CockpitWidgetActionResult?> perform(
    Element element,
    CockpitCommand command,
    CockpitWidgetAdapterContext context,
  ) async {
    onPerformId(command.locator?.cockpitId);
    return CockpitWidgetActionResult(
      handled: true,
      changed: true,
      data: <String, Object?>{'id': command.locator?.cockpitId},
    );
  }
}
