import 'package:flutter/material.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit/src/runtime/cockpit_visual_frame_driver.dart';
import 'package:flutter_test/flutter_test.dart';

// Bypasses the framework test-binding guard so production synthetic-frame
// driving executes while retaining full WidgetTester assertions.
class _OccludedSurfaceBinding extends AutomatedTestWidgetsFlutterBinding {
  final List<Duration?> recordedBeginTimeStamps = <Duration?>[];
  Duration? pinnedSystemTimeStamp;

  @override
  Duration get currentSystemFrameTimeStamp =>
      pinnedSystemTimeStamp ?? super.currentSystemFrameTimeStamp;

  @override
  void handleBeginFrame(Duration? rawTimeStamp) {
    recordedBeginTimeStamps.add(rawTimeStamp);
    super.handleBeginFrame(rawTimeStamp);
  }
}

void main() {
  final binding = _OccludedSurfaceBinding();

  tearDown(() {
    binding.pinnedSystemTimeStamp = null;
    binding.recordedBeginTimeStamps.clear();
    FlutterCockpit.dispose();
  });

  testWidgets(
    'ensureCockpitVisualFrame keeps synthetic timestamps monotonic when the '
    'binding clock stays pinned',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: Text('Pinned clock'))),
      );
      await tester.pumpAndSettle();

      binding.pinnedSystemTimeStamp = const Duration(milliseconds: 100);
      binding.recordedBeginTimeStamps.clear();

      final firstDriven = await tester.runAsync(
        () => ensureCockpitVisualFrame(
          platform: 'web',
          mayAnimate: true,
          force: true,
          stallTimeout: const Duration(milliseconds: 10),
        ),
      );
      final secondDriven = await tester.runAsync(
        () => ensureCockpitVisualFrame(
          platform: 'web',
          mayAnimate: true,
          force: true,
          stallTimeout: const Duration(milliseconds: 10),
        ),
      );

      expect(firstDriven, isTrue);
      expect(secondDriven, isTrue);
      final stamps = binding.recordedBeginTimeStamps
          .whereType<Duration>()
          .toList();
      expect(stamps, hasLength(6));
      for (var index = 1; index < stamps.length; index += 1) {
        expect(
          stamps[index],
          greaterThan(stamps[index - 1]),
          reason: 'Synthetic frame timestamps must strictly increase: $stamps',
        );
      }
    },
  );

  testWidgets(
    'navigate drives synthetic frames and commits route on an occluded web surface',
    (tester) async {
      final previousDebugPrint = debugPrint;
      try {
        FlutterCockpit.initialize(const FlutterCockpitConfiguration());
        final rootKey = GlobalKey<FlutterCockpitRootState>();
        await tester.pumpWidget(
          FlutterCockpitRoot(
            key: rootKey,
            child: MaterialApp(
              initialRoute: '/inbox',
              navigatorObservers: [FlutterCockpit.navigatorObserver],
              routes: <String, WidgetBuilder>{
                '/inbox': (_) =>
                    const Scaffold(body: Center(child: Text('Inbox'))),
                '/command-lab': (_) =>
                    const Scaffold(body: Center(child: Text('Command Lab'))),
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        final executor = rootKey.currentState!.createCommandExecutor(
          platform: 'web',
          postActionSettler: () async {},
          waitTickHandler: (_) async {},
        );

        final result = await tester.runAsync(
          () => executor.execute(
            CockpitCommand(
              commandId: 'nav-command-lab',
              commandType: CockpitCommandType.navigate,
              parameters: const <String, Object?>{
                'path': '/command-lab',
                'mode': 'push',
              },
            ),
          ),
        );

        expect(result!.success, isTrue, reason: result.error?.message);
        expect(FlutterCockpit.binding.currentRouteName.value, '/command-lab');
        expect(find.text('Command Lab'), findsOneWidget);
      } finally {
        debugPrint = previousDebugPrint;
      }
    },
  );

  testWidgets(
    'waitFor drives synthetic frames to commit a stalled route transition',
    (tester) async {
      final previousDebugPrint = debugPrint;
      try {
        FlutterCockpit.initialize(const FlutterCockpitConfiguration());
        final rootKey = GlobalKey<FlutterCockpitRootState>();
        await tester.pumpWidget(
          FlutterCockpitRoot(
            key: rootKey,
            child: MaterialApp(
              initialRoute: '/inbox',
              navigatorObservers: [FlutterCockpit.navigatorObserver],
              routes: <String, WidgetBuilder>{
                '/inbox': (_) =>
                    const Scaffold(body: Center(child: Text('Inbox'))),
                '/command-lab': (_) =>
                    const Scaffold(body: Center(child: Text('Command Lab'))),
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Schedule a route push without pumping any frame afterward, mimicking
        // an occluded browser tab whose compositor stopped emitting vsync.
        FlutterCockpit.binding.navigatorObserver.navigator!.pushNamed(
          '/command-lab',
        );
        expect(binding.hasScheduledFrame, isTrue);

        final executor = rootKey.currentState!.createCommandExecutor(
          platform: 'web',
          postActionSettler: () async {},
          waitTickHandler: (_) async {},
        );

        final result = await tester.runAsync(
          () => executor.execute(
            CockpitCommand(
              commandId: 'wait-command-lab',
              commandType: CockpitCommandType.waitFor,
              timeoutMs: 2000,
              parameters: const <String, Object?>{'routeName': '/command-lab'},
            ),
          ),
        );

        expect(result!.success, isTrue, reason: result.error?.message);
        expect(FlutterCockpit.binding.currentRouteName.value, '/command-lab');
        expect(find.text('Command Lab'), findsOneWidget);
      } finally {
        debugPrint = previousDebugPrint;
      }
    },
  );

  testWidgets(
    'assertStyle settles a 200ms AnimatedTheme transition to the exact dark color',
    (tester) async {
      final previousDebugPrint = debugPrint;
      try {
        const lightSurface = Color(0xFFF6EFE4);
        const darkSurface = Color(0xFF2A221A);
        final themeMode = ValueNotifier<ThemeMode>(ThemeMode.light);
        addTearDown(themeMode.dispose);

        await tester.pumpWidget(
          CockpitSurface(
            routeName: '/detail',
            child: ValueListenableBuilder<ThemeMode>(
              valueListenable: themeMode,
              builder: (context, mode, _) {
                return MaterialApp(
                  themeMode: mode,
                  theme: ThemeData(
                    colorScheme: const ColorScheme.light(surface: lightSurface),
                  ),
                  darkTheme: ThemeData(
                    colorScheme: const ColorScheme.dark(surface: darkSurface),
                  ),
                  home: const _ThemedCard(),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        final surface = tester.state<CockpitSurfaceState>(
          find.byType(CockpitSurface),
        );
        final executor = InAppCockpitCommandExecutor(
          registry: surface.registry,
          rootContextProvider: () => surface.context,
          postActionSettler: () async {},
          waitTickHandler: (_) async {
            await Future<void>.delayed(const Duration(milliseconds: 16));
          },
          platform: 'web',
        );

        // Flip to dark mode without pumping any frame: MaterialApp wraps the
        // subtree in a 200ms AnimatedTheme whose frame now stalls until
        // assertStyle's settleBeforeObservation drives synthetic frames.
        themeMode.value = ThemeMode.dark;
        await tester.runAsync(() async {
          await Future<void>.delayed(Duration.zero);
        });

        final result = await tester.runAsync(
          () => executor.execute(
            CockpitCommand(
              commandId: 'verify-dark-surface',
              commandType: CockpitCommandType.assertStyle,
              locator: const CockpitLocator(key: 'themed-card'),
              parameters: const <String, Object?>{
                'style': <String, Object?>{'backgroundColor': '#FF2A221A'},
              },
            ),
          ),
        );

        expect(result!.success, isTrue, reason: result.error?.message);
        expect(result.actionResult?['matched'], isTrue);
      } finally {
        debugPrint = previousDebugPrint;
      }
    },
  );

  test(
    'CockpitEnvironmentWorldTransport invokes onEnvironmentApplied on change only',
    () async {
      var applyCount = 0;
      final transport = CockpitEnvironmentWorldTransport(
        onEnvironmentApplied: () async {
          applyCount += 1;
        },
      );
      final assets = CockpitWorldAssetStore();
      final darkWorld = CockpitWorld(
        world: 'dark-world',
        environment: CockpitWorldEnvironment(brightness: 'dark'),
      );

      await transport.apply(CockpitWorld(world: 'http-only'), assets);
      expect(applyCount, 0);

      await transport.apply(darkWorld, assets);
      expect(applyCount, 1);

      await transport.apply(darkWorld, assets);
      expect(applyCount, 1);

      await transport.apply(null, assets);
      expect(applyCount, 2);
    },
  );
}

final class _ThemedCard extends StatelessWidget {
  const _ThemedCard();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Container(
          key: const ValueKey<String>('themed-card'),
          width: 160,
          height: 80,
          color: Theme.of(context).colorScheme.surface,
        ),
      ),
    );
  }
}
