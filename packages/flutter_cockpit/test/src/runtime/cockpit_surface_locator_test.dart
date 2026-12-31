import 'package:flutter/material.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('resolves the dismiss intent for an open MenuAnchor', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: CockpitSurface(
          routeName: '/menu',
          child: Scaffold(
            body: MenuAnchor(
              menuChildren: const <Widget>[
                MenuItemButton(child: Text('English')),
              ],
              builder: (context, controller, child) => TextButton(
                onPressed: controller.open,
                child: const Text('Language'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Language'));
    await tester.pumpAndSettle();
    expect(find.text('English'), findsOneWidget);

    final surface = tester.state<CockpitSurfaceState>(
      find.byType(CockpitSurface),
    );
    final dismiss = surface.resolveDismissAction();
    expect(dismiss, isNotNull);
    dismiss!();
    await tester.pumpAndSettle();

    expect(find.text('English'), findsNothing);
  });

  testWidgets('action probes ignore passive targets with the same text', (
    tester,
  ) async {
    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFFFFFFFF),
        builder: (context, child) => CockpitSurface(
          routeName: '/actions',
          child: Material(
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Column(
                children: <Widget>[
                  const Text('Continue'),
                  TextButton(
                    key: const ValueKey<String>('continue-button'),
                    onPressed: () {},
                    child: const Text('Continue'),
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
    final result = surface.probeVisibleLocator(
      const CockpitLocator(text: 'Continue'),
      requiredCommand: CockpitCommandType.tap,
    );

    expect(result.isSuccess, isTrue, reason: '${result.error?.details}');
    expect(result.target?.keyValue, 'continue-button');
  });

  testWidgets('Text selectors reach labels materialized as RichText', (
    tester,
  ) async {
    var selected = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: CockpitSurface(
          routeName: '/periods',
          child: DefaultTabController(
            length: 2,
            child: Scaffold(
              appBar: AppBar(
                bottom: TabBar(
                  onTap: (index) => selected = index,
                  tabs: const <Widget>[
                    Tab(text: '15m'),
                    Tab(text: '4h'),
                  ],
                ),
              ),
              body: const TabBarView(
                children: <Widget>[Text('15m'), Text('4h')],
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
    final locator = CockpitSelector.parse('Text["4h"]');
    final result = surface.probeVisibleLocator(
      locator,
      requiredCommand: CockpitCommandType.tap,
    );
    expect(result.isSuccess, isTrue, reason: '${result.error?.details}');

    result.target!.onTap!.call();
    await tester.pumpAndSettle();
    expect(selected, 1);
  });

  testWidgets('unique keyed action probes skip full target discovery', (
    tester,
  ) async {
    final registry = CockpitTargetRegistry(routeName: '/actions');
    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFFFFFFFF),
        builder: (context, child) => CockpitSurface(
          routeName: '/actions',
          registry: registry,
          child: Material(
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: TextButton(
                key: const ValueKey<String>('continue-button'),
                onPressed: () {},
                child: const Text('Continue'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final discoveredTargetsProvider = registry.discoveredTargetsProvider!;
    var fullDiscoveryCount = 0;
    registry.discoveredTargetsProvider = () {
      fullDiscoveryCount += 1;
      return discoveredTargetsProvider();
    };
    final surface = tester.state<CockpitSurfaceState>(
      find.byType(CockpitSurface),
    );
    final result = surface.probeVisibleLocator(
      const CockpitLocator(key: 'continue-button'),
      requiredCommand: CockpitCommandType.tap,
    );

    expect(result.isSuccess, isTrue, reason: '${result.error?.details}');
    expect(result.target?.keyValue, 'continue-button');
    expect(result.target?.supportedCommands, contains(CockpitCommandType.tap));
    expect(fullDiscoveryCount, 0);
  });

  testWidgets('indexed probes use visual order instead of element order', (
    tester,
  ) async {
    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFFFFFFFF),
        builder: (context, child) => CockpitSurface(
          routeName: '/stack',
          child: Material(
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Stack(
                children: <Widget>[
                  Positioned(
                    left: 20,
                    top: 140,
                    child: TextButton(
                      key: const ValueKey<String>('lower-button'),
                      onPressed: () {},
                      child: const Text('Continue'),
                    ),
                  ),
                  Positioned(
                    left: 20,
                    top: 20,
                    child: TextButton(
                      key: const ValueKey<String>('upper-button'),
                      onPressed: () {},
                      child: const Text('Continue'),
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
    final first = surface.probeVisibleLocator(
      const CockpitLocator(text: 'Continue', index: 0),
      requiredCommand: CockpitCommandType.tap,
    );
    final second = surface.probeVisibleLocator(
      const CockpitLocator(text: 'Continue', index: 1),
      requiredCommand: CockpitCommandType.tap,
    );

    expect(first.isSuccess, isTrue, reason: '${first.error?.details}');
    expect(second.isSuccess, isTrue, reason: '${second.error?.details}');
    expect(first.target?.keyValue, 'upper-button');
    expect(second.target?.keyValue, 'lower-button');
  });

  testWidgets(
    'layered equal labels use hit testing to choose the top actionable control',
    (tester) async {
      var baseTaps = 0;
      var popupTaps = 0;
      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFFFFFFFF),
          builder: (context, child) => CockpitSurface(
            routeName: '/layered-hit-test',
            child: Material(
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: Stack(
                  children: <Widget>[
                    Positioned.fill(
                      child: TextButton(
                        key: const ValueKey<String>('base-buy'),
                        onPressed: () => baseTaps += 1,
                        child: const Text('Buy'),
                      ),
                    ),
                    Positioned.fill(
                      child: TextButton(
                        key: const ValueKey<String>('popup-buy'),
                        onPressed: () => popupTaps += 1,
                        child: const Text('Buy'),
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
      final result = surface.probeVisibleLocator(
        const CockpitLocator(text: 'Buy'),
        requiredCommand: CockpitCommandType.tap,
      );
      expect(result.isSuccess, isTrue, reason: '${result.error?.details}');
      expect(result.target?.keyValue, 'popup-buy');
      result.target?.onTap?.call();
      await tester.pump();

      expect(popupTaps, 1);
      expect(baseTaps, 0);
    },
  );

  testWidgets('fuzzy probes prefer the tightest matching element', (
    tester,
  ) async {
    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFFFFFFFF),
        builder: (context, child) => CockpitSurface(
          routeName: '/fuzzy',
          child: const Material(
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Column(
                children: <Widget>[
                  Text('Save task'),
                  Text('Save task permanently'),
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
    final result = surface.probeVisibleLocator(
      const CockpitLocator(
        text: 'Svae task',
        matchMode: CockpitTextMatchMode.fuzzy,
      ),
    );

    expect(result.isSuccess, isTrue, reason: '${result.error?.details}');
    expect(result.target?.text, 'Save task');
  });

  testWidgets('semantic label probes do not depend on a Tooltip widget', (
    tester,
  ) async {
    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFFFFFFFF),
        builder: (context, child) => CockpitSurface(
          routeName: '/dashboard',
          child: Material(
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Semantics(
                label: 'Open Dashboard navigation',
                button: true,
                child: InkWell(
                  key: const ValueKey<String>('dashboard-navigation'),
                  onTap: () {},
                  child: const Text('Dashboard'),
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
    final result = surface.probeVisibleLocator(
      const CockpitLocator(
        semanticId: 'Dashboard navigation',
        matchMode: CockpitTextMatchMode.contains,
      ),
      requiredCommand: CockpitCommandType.tap,
    );

    expect(result.isSuccess, isTrue, reason: '${result.error?.details}');
    expect(result.target?.keyValue, 'dashboard-navigation');
    expect(result.target?.tooltip, isNull);
  });

  testWidgets(
    'source-derived structure can gesture a custom control without keys or semantics',
    (tester) async {
      var activated = false;
      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFFFFFFFF),
          builder: (context, child) => CockpitSurface(
            routeName: '/source-control',
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: ExcludeSemantics(
                child: SourceOnlyButton(
                  onPressed: () => activated = true,
                  child: const Text('Run source action'),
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
      final passive = surface.probeVisibleLocator(
        const CockpitLocator(text: 'Run source action'),
        requiredCommand: CockpitCommandType.tap,
      );
      expect(passive.isSuccess, isTrue, reason: '${passive.error?.details}');
      expect(
        passive.target?.supportedCommands,
        isNot(contains(CockpitCommandType.tap)),
      );

      final locator = CockpitSelector.parse(
        'SourceOnlyButton >> Text["Run source action"]',
      );
      final sourceTarget = surface.probeVisibleLocator(
        locator,
        requiredCommand: CockpitCommandType.tap,
      );
      expect(
        sourceTarget.isSuccess,
        isTrue,
        reason: '${sourceTarget.error?.details}',
      );
      expect(
        sourceTarget.target?.supportedCommands,
        contains(CockpitCommandType.tap),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: surface.registry,
        locatorProbe: surface.probeVisibleLocator,
        gestureHandler: surface.performGesture,
      );
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'source-gesture-tap',
          commandType: CockpitCommandType.tap,
          locator: locator,
        ),
      );
      await tester.pump();

      expect(result.success, isTrue, reason: '${result.error?.details}');
      expect(activated, isTrue);
    },
  );

  testWidgets('source-derived structure retains GestureDetector ancestors', (
    tester,
  ) async {
    var activated = false;
    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFFFFFFFF),
        builder: (context, child) => CockpitSurface(
          routeName: '/gesture-source',
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: ExcludeSemantics(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onDoubleTap: () => activated = true,
                child: const SizedBox(
                  width: 220,
                  height: 48,
                  child: Center(child: Text('Run source gesture')),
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
    final locator = CockpitSelector.parse(
      'GestureDetector >> Text["Run source gesture"]',
    );
    final sourceTarget = surface.probeVisibleLocator(
      locator,
      requiredCommand: CockpitCommandType.doubleTap,
    );
    expect(
      sourceTarget.isSuccess,
      isTrue,
      reason: '${sourceTarget.error?.details}',
    );

    final executor = InAppCockpitCommandExecutor(
      registry: surface.registry,
      locatorProbe: surface.probeVisibleLocator,
      gestureHandler: surface.performGesture,
    );
    final result = await executor.execute(
      CockpitCommand(
        commandId: 'source-gesture-double',
        commandType: CockpitCommandType.doubleTap,
        locator: locator,
      ),
    );
    await tester.pump();

    expect(result.success, isTrue, reason: '${result.error?.details}');
    expect(activated, isTrue);
  });

  testWidgets(
    'source-derived type scopes operate unlabeled custom controls accurately',
    (tester) async {
      var primaryActivations = 0;
      var secondaryActivations = 0;
      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFFFFFFFF),
          builder: (context, child) => CockpitSurface(
            routeName: '/source-types',
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: ExcludeSemantics(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    PrimarySourceRegion(
                      child: SourceGlyphButton(
                        onPressed: () => primaryActivations += 1,
                      ),
                    ),
                    SecondarySourceRegion(
                      child: SourceGlyphButton(
                        onPressed: () => secondaryActivations += 1,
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
      final unscoped = surface.probeVisibleLocator(
        CockpitSelector.parse('[type="SourceGlyphButton"]'),
        requiredCommand: CockpitCommandType.tap,
      );
      expect(unscoped.isSuccess, isFalse);
      expect(unscoped.error?.code, CockpitCommandError.ambiguousTargetCode);
      expect(unscoped.error?.details['candidateCount'], 2);

      final locator = CockpitSelector.parse(
        'PrimarySourceRegion >> [type="SourceGlyphButton"]',
      );
      final scoped = surface.probeVisibleLocator(
        locator,
        requiredCommand: CockpitCommandType.tap,
      );
      expect(scoped.isSuccess, isTrue, reason: '${scoped.error?.details}');
      expect(
        scoped.target?.supportedCommands,
        contains(CockpitCommandType.tap),
      );

      final executor = InAppCockpitCommandExecutor(
        registry: surface.registry,
        locatorProbe: surface.probeVisibleLocator,
        gestureHandler: surface.performGesture,
      );
      final result = await executor.execute(
        CockpitCommand(
          commandId: 'source-type-scope-tap',
          commandType: CockpitCommandType.tap,
          locator: locator,
        ),
      );
      await tester.pump();

      expect(result.success, isTrue, reason: '${result.error?.details}');
      expect(primaryActivations, 1);
      expect(secondaryActivations, 0);
    },
  );

  testWidgets('nearest reveal moves a fixed-overlay-covered target to center', (
    tester,
  ) async {
    var targetTaps = 0;
    var overlayTaps = 0;
    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFFFFFFFF),
        builder: (context, child) => CockpitSurface(
          routeName: '/overlay',
          child: Material(
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Stack(
                children: <Widget>[
                  ListView(
                    children: <Widget>[
                      const SizedBox(height: 420),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: TextButton(
                          onPressed: () => targetTaps += 1,
                          child: const Text('Open covered action'),
                        ),
                      ),
                      const SizedBox(height: 400),
                    ],
                  ),
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: GestureDetector(
                      onTap: () => overlayTaps += 1,
                      behavior: HitTestBehavior.opaque,
                      child: Container(
                        height: 180,
                        color: const Color(0xFF101214),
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
    final revealed = await surface.ensureLocatorVisible(
      const CockpitLocator(text: 'Open covered action'),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open covered action'));
    await tester.pump();

    expect(revealed, isTrue);
    expect(targetTaps, 1);
    expect(overlayTaps, 0);
  });

  testWidgets(
    'layered Overlay entries use hit testing to choose the top matching action',
    (tester) async {
      var baseTaps = 0;
      var topTaps = 0;
      final base = OverlayEntry(
        builder: (context) => Positioned.fill(
          child: TextButton(
            onPressed: () => baseTaps += 1,
            child: const Text('Checkout'),
          ),
        ),
      );
      final top = OverlayEntry(
        builder: (context) => Positioned.fill(
          child: TextButton(
            onPressed: () => topTaps += 1,
            child: const Text('Checkout'),
          ),
        ),
      );
      addTearDown(base.remove);
      addTearDown(top.remove);

      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFFFFFFFF),
          builder: (context, child) => CockpitSurface(
            routeName: '/overlay-entries',
            child: Material(
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: Overlay(initialEntries: <OverlayEntry>[base, top]),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final surface = tester.state<CockpitSurfaceState>(
        find.byType(CockpitSurface),
      );
      final result = surface.probeVisibleLocator(
        const CockpitLocator(text: 'Checkout'),
        requiredCommand: CockpitCommandType.tap,
      );
      expect(result.isSuccess, isTrue, reason: result.error?.message);
      result.target?.onTap?.call();
      await tester.pump();

      expect(topTaps, 1);
      expect(baseTaps, 0);
    },
  );

  testWidgets(
    'probe tries fallback locators after an indexed locator misses and '
    'returns targetNotFound for negative index with text ancestor',
    (tester) async {
      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFFFFFFFF),
          builder: (context, child) => CockpitSurface(
            routeName: '/probe-index',
            child: Material(
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: Column(
                  children: <Widget>[
                    const Text('Row A'),
                    ElevatedButton(
                      key: const ValueKey<String>('fallback-btn'),
                      onPressed: () {},
                      child: const Text('Open'),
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

      final withFallback = surface.probeVisibleLocator(
        const CockpitLocator(
          text: 'Missing',
          index: 0,
          fallbacks: <CockpitLocator>[CockpitLocator(key: 'fallback-btn')],
        ),
        requiredCommand: CockpitCommandType.tap,
      );
      expect(
        withFallback.isSuccess,
        isTrue,
        reason: '${withFallback.error?.details}',
      );
      expect(withFallback.target?.keyValue, 'fallback-btn');

      final negativeIndex = surface.probeVisibleLocator(
        const CockpitLocator(
          text: 'Open',
          index: -1,
          ancestor: CockpitLocator(text: 'Row A'),
        ),
        requiredCommand: CockpitCommandType.tap,
      );
      expect(negativeIndex.isSuccess, isFalse);
      expect(negativeIndex.error?.code, CockpitCommandError.targetNotFoundCode);
    },
  );
}

final class SourceOnlyButton extends StatelessWidget {
  const SourceOnlyButton({required this.onPressed, required this.child});

  final VoidCallback onPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerUp: (_) => onPressed(),
      child: SizedBox(width: 220, height: 48, child: Center(child: child)),
    );
  }
}

final class SourceGlyphButton extends StatelessWidget {
  const SourceGlyphButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerUp: (_) => onPressed(),
      child: const SizedBox(width: 80, height: 48),
    );
  }
}

final class PrimarySourceRegion extends StatelessWidget {
  const PrimarySourceRegion({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

final class SecondarySourceRegion extends StatelessWidget {
  const SecondarySourceRegion({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}
