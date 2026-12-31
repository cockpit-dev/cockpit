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
      var navIndex = 0;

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
                    const TextField(
                      key: ValueKey('search-field'),
                      decoration: InputDecoration(labelText: 'Search'),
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
                              onPressed: () {},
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
                              onPressed: () {},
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

      final filled = surface.probeVisibleLocator(
        CockpitSelector.parse('btn["Save changes"]'),
        requiredCommand: CockpitCommandType.tap,
      );
      expect(filled.isSuccess, isTrue, reason: '${filled.error?.details}');
      expect(filled.target?.keyValue, 'save-filled');
      filled.target!.onTap?.call();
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

      final textBtn = surface.probeVisibleLocator(
        CockpitSelector.parse('btn["Cancel"]'),
        requiredCommand: CockpitCommandType.tap,
      );
      expect(textBtn.isSuccess, isTrue, reason: '${textBtn.error?.details}');
      expect(textBtn.target?.keyValue, 'cancel-btn');
      textBtn.target!.onTap?.call();
      expect(textTapped, 1);

      final iconBtn = surface.probeVisibleLocator(
        CockpitSelector.parse('btn["Delete item"]'),
        requiredCommand: CockpitCommandType.tap,
      );
      expect(iconBtn.isSuccess, isTrue, reason: '${iconBtn.error?.details}');
      expect(iconBtn.target?.keyValue, 'delete-icon');
      iconBtn.target!.onTap?.call();
      expect(iconTapped, 1);

      final search = surface.probeVisibleLocator(
        CockpitSelector.parse('input["Search"]'),
        requiredCommand: CockpitCommandType.enterText,
      );
      expect(search.isSuccess, isTrue, reason: '${search.error?.details}');
      expect(search.target?.keyValue, 'search-field');

      final inboxTab = surface.probeVisibleLocator(
        CockpitSelector.parse('tab["Inbox"]'),
        requiredCommand: CockpitCommandType.tap,
      );
      expect(inboxTab.isSuccess, isTrue, reason: '${inboxTab.error?.details}');
      expect(
        inboxTab.target?.supportedCommands,
        contains(CockpitCommandType.tap),
      );

      final doneTab = surface.probeVisibleLocator(
        CockpitSelector.parse('tab["Done"]'),
        requiredCommand: CockpitCommandType.tap,
      );
      expect(doneTab.isSuccess, isTrue, reason: '${doneTab.error?.details}');
      doneTab.target!.onTap?.call();
      await tester.pumpAndSettle();
      expect(navIndex, 1);

      final check = surface.probeVisibleLocator(
        CockpitSelector.parse('check["High priority"]'),
        requiredCommand: CockpitCommandType.tap,
      );
      expect(check.isSuccess, isTrue, reason: '${check.error?.details}');
      expect(check.target?.keyValue, 'high-check');

      final toggle = surface.probeVisibleLocator(
        CockpitSelector.parse('switch["Compact mode"]'),
        requiredCommand: CockpitCommandType.tap,
      );
      expect(toggle.isSuccess, isTrue, reason: '${toggle.error?.details}');
      expect(toggle.target?.keyValue, 'compact-switch');

      final driftOpenBtn = surface.probeVisibleLocator(
        CockpitSelector.parse('"Verify Drift world seed" >> btn["Open"]'),
        requiredCommand: CockpitCommandType.tap,
      );
      expect(
        driftOpenBtn.isSuccess,
        isTrue,
        reason: '${driftOpenBtn.error?.details}',
      );
      expect(driftOpenBtn.target?.keyValue, 'drift-open');

      final driftOpenText = surface.probeVisibleLocator(
        CockpitSelector.parse('"Verify Drift world seed" >> "Open"'),
      );
      expect(
        driftOpenText.isSuccess,
        isTrue,
        reason: '${driftOpenText.error?.details}',
      );
      expect(driftOpenText.target?.keyValue, 'drift-open');

      final briefOpen = surface.probeVisibleLocator(
        CockpitSelector.parse('*"Queue brief" >> btn["Open"]'),
        requiredCommand: CockpitCommandType.tap,
      );
      expect(
        briefOpen.isSuccess,
        isTrue,
        reason: '${briefOpen.error?.details}',
      );
      expect(briefOpen.target?.keyValue, 'brief-open');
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
                    RadioGroup<String>(
                      groupValue: radioValue,
                      onChanged: (value) =>
                          setState(() => radioValue = value ?? radioValue),
                      child: const Column(
                        children: [
                          RadioListTile<String>(
                            key: ValueKey('radio-daily'),
                            title: Text('Daily'),
                            value: 'daily',
                          ),
                          RadioListTile<String>(
                            key: ValueKey('radio-weekly'),
                            title: Text('Weekly'),
                            value: 'weekly',
                          ),
                        ],
                      ),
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
                            onPressed: () {},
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
                            onPressed: () {},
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

    final detailsTab = surface.probeVisibleLocator(
      CockpitSelector.parse('tab["Details"]'),
      requiredCommand: CockpitCommandType.tap,
    );
    expect(
      detailsTab.isSuccess,
      isTrue,
      reason: '${detailsTab.error?.details}',
    );
    detailsTab.target!.onTap?.call();
    await tester.pumpAndSettle();
    expect(selectedTab, 1);

    final weeklyRadio = surface.probeVisibleLocator(
      CockpitSelector.parse('radio["Weekly"]'),
      requiredCommand: CockpitCommandType.tap,
    );
    expect(
      weeklyRadio.isSuccess,
      isTrue,
      reason: '${weeklyRadio.error?.details}',
    );
    expect(weeklyRadio.target?.keyValue, 'radio-weekly');

    final slider = surface.probeVisibleLocator(
      CockpitSelector.parse('slider@volume-slider'),
    );
    expect(slider.isSuccess, isTrue, reason: '${slider.error?.details}');
    expect(slider.target?.keyValue, 'volume-slider');

    final secondOpen = surface.probeVisibleLocator(
      CockpitSelector.parse('"Shared title" >> btn["Open"]:nth(2)'),
      requiredCommand: CockpitCommandType.tap,
    );
    expect(
      secondOpen.isSuccess,
      isTrue,
      reason: '${secondOpen.error?.details}',
    );
    expect(secondOpen.target?.keyValue, 'second-open');
  });
}
