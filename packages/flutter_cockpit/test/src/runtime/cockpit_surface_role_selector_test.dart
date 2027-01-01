import 'package:flutter/material.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'resolves semantic role selectors across real Material controls',
    (tester) async {
      var checked = false;
      var switched = false;
      var filledTapped = 0;
      var textTapped = 0;
      var iconTapped = 0;
      var driftOpened = 0;
      var briefOpened = 0;
      var navIndex = 0;
      final searchController = TextEditingController();
      addTearDown(searchController.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: CockpitSurface(
            routeName: '/roles',
            child: StatefulBuilder(
              builder: (context, setState) => Scaffold(
                appBar: AppBar(title: const Text('Inbox')),
                bottomNavigationBar: NavigationBar(
                  selectedIndex: navIndex,
                  onDestinationSelected: (index) =>
                      setState(() => navIndex = index),
                  destinations: const [
                    NavigationDestination(
                      icon: Icon(Icons.inbox),
                      label: 'Inbox',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.done),
                      label: 'Done',
                    ),
                  ],
                ),
                body: ListView(
                  children: [
                    TextField(
                      key: const ValueKey('search-field'),
                      controller: searchController,
                      decoration: const InputDecoration(labelText: 'Search'),
                    ),
                    FilledButton(
                      key: const ValueKey('save-filled'),
                      onPressed: () => filledTapped += 1,
                      child: const Text('Save changes'),
                    ),
                    TextButton(
                      key: const ValueKey('cancel-btn'),
                      onPressed: () => textTapped += 1,
                      child: const Text('Cancel'),
                    ),
                    IconButton(
                      key: const ValueKey('delete-icon'),
                      tooltip: 'Delete item',
                      onPressed: () => iconTapped += 1,
                      icon: const Icon(Icons.delete),
                    ),
                    CheckboxListTile(
                      key: const ValueKey('high-check'),
                      title: const Text('High priority'),
                      value: checked,
                      onChanged: (value) =>
                          setState(() => checked = value ?? false),
                    ),
                    SwitchListTile(
                      key: const ValueKey('compact-switch'),
                      title: const Text('Compact mode'),
                      value: switched,
                      onChanged: (value) => setState(() => switched = value),
                    ),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Column(
                          children: [
                            const Text('Verify Drift world seed'),
                            FilledButton(
                              key: const ValueKey('drift-open'),
                              onPressed: () => driftOpened += 1,
                              child: const Text('Open'),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Column(
                          children: [
                            const Text('Queue brief summary'),
                            FilledButton(
                              key: const ValueKey('brief-open'),
                              onPressed: () => briefOpened += 1,
                              child: const Text('Open'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final surface = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final executor = InAppCockpitCommandExecutor(
        registry: surface.registry,
        snapshotProvider: surface.snapshot,
        locatorProbe: surface.probeVisibleLocator,
        waitTickHandler: tester.pump,
        postActionSettler: tester.pumpAndSettle,
      );

      final filled = await executor.execute(
        CockpitCommand(
          commandId: 'tap-filled',
          commandType: CockpitCommandType.tap,
          locator: CockpitSelector.parse('btn["Save changes"]'),
        ),
      );
      expect(filled.success, isTrue, reason: '${filled.error?.details}');
      expect(filledTapped, 1);

      final containsBtn = surface.probeVisibleLocator(
        CockpitSelector.parse('btn*"Save"'),
        requiredCommand: CockpitCommandType.tap,
      );
      expect(
        containsBtn.isSuccess,
        isTrue,
        reason: '${containsBtn.error?.details}',
      );
      expect(containsBtn.target?.keyValue, 'save-filled');

      final fuzzyText = surface.probeVisibleLocator(
        CockpitSelector.parse('~"Save chnges"'),
        requiredCommand: CockpitCommandType.tap,
      );
      expect(
        fuzzyText.isSuccess,
        isTrue,
        reason: '${fuzzyText.error?.details}',
      );
      expect(fuzzyText.target?.keyValue, 'save-filled');

      final containsText = surface.probeVisibleLocator(
        CockpitSelector.parse('*"Queue brief"'),
      );
      expect(
        containsText.isSuccess,
        isTrue,
        reason: '${containsText.error?.details}',
      );
      expect(containsText.target?.text, contains('Queue brief'));

      final textBtn = await executor.execute(
        CockpitCommand(
          commandId: 'tap-cancel',
          commandType: CockpitCommandType.tap,
          locator: CockpitSelector.parse('btn["Cancel"]'),
        ),
      );
      expect(textBtn.success, isTrue, reason: '${textBtn.error?.details}');
      expect(textTapped, 1);

      final iconBtn = await executor.execute(
        CockpitCommand(
          commandId: 'tap-delete',
          commandType: CockpitCommandType.tap,
          locator: CockpitSelector.parse('btn["Delete item"]'),
        ),
      );
      expect(iconBtn.success, isTrue, reason: '${iconBtn.error?.details}');
      expect(iconTapped, 1);

      final search = await executor.execute(
        CockpitCommand(
          commandId: 'type-search',
          commandType: CockpitCommandType.enterText,
          locator: CockpitSelector.parse('input["Search"]'),
          parameters: const <String, Object?>{'text': 'audit'},
        ),
      );
      expect(search.success, isTrue, reason: '${search.error?.details}');
      expect(searchController.text, 'audit');

      final inboxTab = surface.probeVisibleLocator(
        CockpitSelector.parse('tab["Inbox"]'),
        requiredCommand: CockpitCommandType.tap,
      );
      expect(inboxTab.isSuccess, isTrue, reason: '${inboxTab.error?.details}');
      expect(
        inboxTab.target?.supportedCommands,
        contains(CockpitCommandType.tap),
      );

      final doneTab = await executor.execute(
        CockpitCommand(
          commandId: 'tap-done-tab',
          commandType: CockpitCommandType.tap,
          locator: CockpitSelector.parse('tab["Done"]'),
        ),
      );
      expect(doneTab.success, isTrue, reason: '${doneTab.error?.details}');
      expect(navIndex, 1);

      final check = await executor.execute(
        CockpitCommand(
          commandId: 'toggle-check',
          commandType: CockpitCommandType.tap,
          locator: CockpitSelector.parse('check["High priority"]'),
        ),
      );
      expect(check.success, isTrue, reason: '${check.error?.details}');
      expect(checked, isTrue);

      final toggle = await executor.execute(
        CockpitCommand(
          commandId: 'toggle-switch',
          commandType: CockpitCommandType.tap,
          locator: CockpitSelector.parse('switch["Compact mode"]'),
        ),
      );
      expect(toggle.success, isTrue, reason: '${toggle.error?.details}');
      expect(switched, isTrue);

      final driftOpenBtn = await executor.execute(
        CockpitCommand(
          commandId: 'tap-drift-open',
          commandType: CockpitCommandType.tap,
          locator: CockpitSelector.parse(
            '"Verify Drift world seed" >> btn["Open"]',
          ),
        ),
      );
      expect(
        driftOpenBtn.success,
        isTrue,
        reason: '${driftOpenBtn.error?.details}',
      );
      expect(driftOpened, 1);

      final driftOpenText = surface.probeVisibleLocator(
        CockpitSelector.parse('"Verify Drift world seed" >> "Open"'),
      );
      expect(
        driftOpenText.isSuccess,
        isTrue,
        reason: '${driftOpenText.error?.details}',
      );
      expect(driftOpenText.target?.keyValue, 'drift-open');

      final briefOpen = await executor.execute(
        CockpitCommand(
          commandId: 'tap-brief-open',
          commandType: CockpitCommandType.tap,
          locator: CockpitSelector.parse('*"Queue brief" >> btn["Open"]'),
        ),
      );
      expect(briefOpen.success, isTrue, reason: '${briefOpen.error?.details}');
      expect(briefOpened, 1);
    },
  );

  testWidgets('resolves dialog >> btn[...] against AlertDialog', (
    tester,
  ) async {
    var confirmed = false;
    await tester.pumpWidget(
      CockpitSurface(
        routeName: '/dialogs',
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Column(
                children: [
                  TextButton(
                    key: const ValueKey('page-ok'),
                    onPressed: () {},
                    child: const Text('OK'),
                  ),
                  FilledButton(
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (_) => AlertDialog(
                        title: const Text('Confirm action'),
                        actions: [
                          TextButton(
                            key: const ValueKey('dialog-ok'),
                            onPressed: () => confirmed = true,
                            child: const Text('OK'),
                          ),
                        ],
                      ),
                    ),
                    child: const Text('Open dialog'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open dialog'));
    await tester.pumpAndSettle();

    final surface = tester.state<CockpitSurfaceState>(
      find.byType(CockpitSurface),
    );
    final dialogOk = surface.probeVisibleLocator(
      CockpitSelector.parse('dialog >> btn["OK"]'),
      requiredCommand: CockpitCommandType.tap,
    );
    expect(dialogOk.isSuccess, isTrue, reason: '${dialogOk.error?.details}');
    expect(dialogOk.target?.keyValue, 'dialog-ok');
    dialogOk.target!.onTap?.call();
    expect(confirmed, isTrue);

    final scopedDialogOk = surface.probeVisibleLocator(
      CockpitSelector.parse('dialog["Confirm action"] >> btn["OK"]'),
      requiredCommand: CockpitCommandType.tap,
    );
    expect(
      scopedDialogOk.isSuccess,
      isTrue,
      reason: '${scopedDialogOk.error?.details}',
    );
    expect(scopedDialogOk.target?.keyValue, 'dialog-ok');
  });

  testWidgets('resolves TabBar tabs, radio, slider, and Card :nth()', (
    tester,
  ) async {
    var selectedTab = 0;
    var radioValue = 'daily';
    var volume = 0.5;
    var firstOpened = 0;
    var secondOpened = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: CockpitSurface(
          routeName: '/controls',
          child: DefaultTabController(
            length: 2,
            child: StatefulBuilder(
              builder: (context, setState) => Scaffold(
                appBar: AppBar(
                  title: const Text('Details'),
                  bottom: TabBar(
                    onTap: (index) => setState(() => selectedTab = index),
                    tabs: const [
                      Tab(text: 'Overview'),
                      Tab(text: 'Details'),
                    ],
                  ),
                ),
                body: Column(
                  children: [
                    Column(
                      children: [
                        RadioListTile<String>(
                          key: const ValueKey('radio-daily'),
                          title: const Text('Daily'),
                          value: 'daily',
                          // Keep Flutter 3.32 compatibility (RadioGroup arrived later).
                          // ignore: deprecated_member_use
                          groupValue: radioValue,
                          // ignore: deprecated_member_use
                          onChanged: (value) =>
                              setState(() => radioValue = value ?? radioValue),
                        ),
                        RadioListTile<String>(
                          key: const ValueKey('radio-weekly'),
                          title: const Text('Weekly'),
                          value: 'weekly',
                          // ignore: deprecated_member_use
                          groupValue: radioValue,
                          // ignore: deprecated_member_use
                          onChanged: (value) =>
                              setState(() => radioValue = value ?? radioValue),
                        ),
                      ],
                    ),
                    Slider(
                      key: const ValueKey('volume-slider'),
                      value: volume,
                      semanticFormatterCallback: (value) => 'Volume $value',
                      onChanged: (value) => setState(() => volume = value),
                    ),
                    Card(
                      child: Column(
                        children: [
                          const Text('Shared title'),
                          FilledButton(
                            key: const ValueKey('first-open'),
                            onPressed: () => firstOpened += 1,
                            child: const Text('Open'),
                          ),
                        ],
                      ),
                    ),
                    Card(
                      child: Column(
                        children: [
                          const Text('Shared title'),
                          FilledButton(
                            key: const ValueKey('second-open'),
                            onPressed: () => secondOpened += 1,
                            child: const Text('Open'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final surface = tester.state<CockpitSurfaceState>(
      find.byType(CockpitSurface),
    );
    final executor = InAppCockpitCommandExecutor(
      registry: surface.registry,
      snapshotProvider: surface.snapshot,
      locatorProbe: surface.probeVisibleLocator,
      waitTickHandler: tester.pump,
      postActionSettler: tester.pumpAndSettle,
    );

    final detailsTab = await executor.execute(
      CockpitCommand(
        commandId: 'tap-details-tab',
        commandType: CockpitCommandType.tap,
        locator: CockpitSelector.parse('tab["Details"]'),
      ),
    );
    expect(detailsTab.success, isTrue, reason: '${detailsTab.error?.details}');
    expect(selectedTab, 1);

    final weeklyRadio = await executor.execute(
      CockpitCommand(
        commandId: 'tap-weekly-radio',
        commandType: CockpitCommandType.tap,
        locator: CockpitSelector.parse('radio["Weekly"]'),
      ),
    );
    expect(
      weeklyRadio.success,
      isTrue,
      reason: '${weeklyRadio.error?.details}',
    );
    expect(radioValue, 'weekly');

    final slider = await executor.execute(
      CockpitCommand(
        commandId: 'increase-volume',
        commandType: CockpitCommandType.increase,
        locator: CockpitSelector.parse('slider@volume-slider'),
      ),
    );
    expect(slider.success, isTrue, reason: '${slider.error?.details}');
    expect(volume, greaterThan(0.5));

    final secondOpen = await executor.execute(
      CockpitCommand(
        commandId: 'tap-second-open',
        commandType: CockpitCommandType.tap,
        locator: CockpitSelector.parse('"Shared title" >> btn["Open"]:nth(2)'),
      ),
    );
    expect(secondOpen.success, isTrue, reason: '${secondOpen.error?.details}');
    expect(firstOpened, 0);
    expect(secondOpened, 1);
  });
}
