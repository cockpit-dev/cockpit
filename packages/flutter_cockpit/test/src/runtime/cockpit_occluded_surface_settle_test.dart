import 'package:flutter/material.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit/src/runtime/cockpit_visual_frame_driver.dart';
import 'package:flutter_test/flutter_test.dart';

// Bypasses the framework test-binding guard so production synthetic-frame
// driving executes while retaining full WidgetTester assertions.
class _OccludedSurfaceBinding extends AutomatedTestWidgetsFlutterBinding {
  final List<Duration?> recordedBeginTimeStamps = <Duration?>[];
  void Function(Duration? rawTimeStamp)? onBeginFrame;
  Duration? pinnedSystemTimeStamp;

  @override
  Duration get currentSystemFrameTimeStamp =>
      pinnedSystemTimeStamp ?? super.currentSystemFrameTimeStamp;

  @override
  void handleBeginFrame(Duration? rawTimeStamp) {
    recordedBeginTimeStamps.add(rawTimeStamp);
    onBeginFrame?.call(rawTimeStamp);
    super.handleBeginFrame(rawTimeStamp);
  }
}

void main() {
  final binding = _OccludedSurfaceBinding();

  tearDown(() {
    binding.pinnedSystemTimeStamp = null;
    binding.onBeginFrame = null;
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
      expect(stamps, hasLength(2));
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
    'ensureCockpitVisualFrame never advances synthetic timestamps past real '
    'wall time or triggers negative AnimationController elapsed time',
    (tester) async {
      final errors = <FlutterErrorDetails>[];
      final previousOnError = FlutterError.onError;
      final bool driven;
      final List<Duration> stamps;
      final wallWatch = Stopwatch()..start();
      final observedBudgetAtFrame = <Duration>[];
      late final Duration initialSystemTimeStamp;
      try {
        FlutterError.onError = errors.add;

        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: _RepeatingAnimationBox())),
        );
        // Pump one frame so the ticker starts, then simulate a stalled engine.
        await tester.pump();

        initialSystemTimeStamp =
            binding.currentSystemFrameTimeStamp +
            const Duration(milliseconds: 500);
        binding.pinnedSystemTimeStamp = initialSystemTimeStamp;
        binding.recordedBeginTimeStamps.clear();
        wallWatch.reset();
        binding.onBeginFrame = (_) {
          observedBudgetAtFrame.add(initialSystemTimeStamp + wallWatch.elapsed);
        };

        driven =
            await tester.runAsync(
              () => ensureCockpitVisualFrame(
                platform: 'macos',
                mayAnimate: true,
                force: true,
                stallTimeout: const Duration(milliseconds: 50),
                budget: const Duration(milliseconds: 120),
              ),
            ) ??
            false;

        stamps = binding.recordedBeginTimeStamps.whereType<Duration>().toList();

        // Deliver a real engine frame right after the synthetic batch ends.
        binding.onBeginFrame = null;
        final realTimeStamp = initialSystemTimeStamp + wallWatch.elapsed;
        binding.pinnedSystemTimeStamp = realTimeStamp;
        binding.handleBeginFrame(realTimeStamp);
        binding.handleDrawFrame();
      } finally {
        FlutterError.onError = previousOnError;
      }

      expect(driven, isTrue);
      expect(
        stamps.length,
        greaterThanOrEqualTo(2),
        reason:
            'hasScheduledFrame=${binding.hasScheduledFrame} '
            'phase=${binding.schedulerPhase} '
            'transient=${binding.transientCallbackCount} '
            'errors=${errors.map((e) => e.exceptionAsString()).toList()} '
            'stamps=$stamps budget=$observedBudgetAtFrame '
            'elapsed=${wallWatch.elapsed}',
      );
      for (var i = 0; i < stamps.length; i += 1) {
        expect(
          stamps[i],
          lessThanOrEqualTo(observedBudgetAtFrame[i]),
          reason:
              'Synthetic timestamp ${stamps[i]} jumped ahead of real wall '
              'time ${observedBudgetAtFrame[i]}',
        );
        if (i > 0) {
          expect(stamps[i], greaterThan(stamps[i - 1]));
        }
      }
      expect(
        errors,
        isEmpty,
        reason: errors.map((e) => e.exceptionAsString()).join('\n'),
      );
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

  testWidgets(
    'waitForUiIdle settles before timeout on a live CircularProgressIndicator',
    (tester) async {
      final previousDebugPrint = debugPrint;
      try {
        FlutterCockpit.initialize(const FlutterCockpitConfiguration());
        final rootKey = GlobalKey<FlutterCockpitRootState>();
        await tester.pumpWidget(
          FlutterCockpitRoot(
            key: rootKey,
            child: const MaterialApp(
              home: Scaffold(body: Center(child: CircularProgressIndicator())),
            ),
          ),
        );
        await tester.pump();

        final rootWatch = Stopwatch()..start();
        final rootIdle = await tester.runAsync(
          () => rootKey.currentState!.waitForUiIdle(
            quietWindow: const Duration(milliseconds: 64),
            timeout: const Duration(milliseconds: 2000),
            includeNetworkIdle: false,
          ),
        );
        rootWatch.stop();
        expect(rootIdle, isTrue);
        expect(rootWatch.elapsedMilliseconds, lessThan(1500));

        final executor = rootKey.currentState!.createCommandExecutor(
          platform: 'web',
          postActionSettler: () async {},
        );
        final cmdWatch = Stopwatch()..start();
        final cmdResult = await tester.runAsync(
          () => executor.execute(
            CockpitCommand(
              commandId: 'wait-idle-spinner',
              commandType: CockpitCommandType.waitForUiIdle,
              timeoutMs: 2000,
              parameters: const <String, Object?>{
                'quietWindowMs': 64,
                'timeoutMs': 2000,
                'includeNetworkIdle': false,
              },
            ),
          ),
        );
        cmdWatch.stop();
        expect(cmdResult!.success, isTrue, reason: cmdResult.error?.message);
        expect(cmdWatch.elapsedMilliseconds, lessThan(1500));
      } finally {
        debugPrint = previousDebugPrint;
      }
    },
  );

  testWidgets(
    'navigate targets deepest visible nested Navigator and ignores offstage navigators',
    (tester) async {
      final previousDebugPrint = debugPrint;
      try {
        FlutterCockpit.initialize(const FlutterCockpitConfiguration());
        final rootKey = GlobalKey<FlutterCockpitRootState>();
        final pushedRoot = <String>[];
        final pushedVisibleNested = <String>[];
        final pushedOffstageNested = <String>[];

        await tester.pumpWidget(
          FlutterCockpitRoot(
            key: rootKey,
            child: MaterialApp(
              navigatorObservers: [FlutterCockpit.navigatorObserver],
              onGenerateRoute: (settings) {
                if (settings.name != '/') {
                  pushedRoot.add(settings.name ?? '');
                }
                return MaterialPageRoute<void>(
                  settings: settings,
                  builder: (_) => Scaffold(
                    body: Stack(
                      children: <Widget>[
                        Offstage(
                          offstage: true,
                          child: Navigator(
                            onGenerateRoute: (nested) {
                              if (nested.name != '/') {
                                pushedOffstageNested.add(nested.name ?? '');
                              }
                              return MaterialPageRoute<void>(
                                settings: nested,
                                builder: (_) => const Text('Offstage'),
                              );
                            },
                          ),
                        ),
                        Navigator(
                          onGenerateRoute: (nested) {
                            if (nested.name != '/') {
                              pushedVisibleNested.add(nested.name ?? '');
                            }
                            return MaterialPageRoute<void>(
                              settings: nested,
                              builder: (_) => Text('Nested ${nested.name}'),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                );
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
              commandId: 'nav-nested',
              commandType: CockpitCommandType.navigate,
              parameters: const <String, Object?>{
                'path': '/child',
                'mode': 'push',
              },
            ),
          ),
        );
        expect(result!.success, isTrue, reason: result.error?.message);
        expect(pushedVisibleNested, const <String>['/child']);
        expect(pushedOffstageNested, isEmpty);
        expect(pushedRoot, isEmpty);
      } finally {
        debugPrint = previousDebugPrint;
      }
    },
  );
}

final class _RepeatingAnimationBox extends StatefulWidget {
  const _RepeatingAnimationBox();

  @override
  State<_RepeatingAnimationBox> createState() => _RepeatingAnimationBoxState();
}

final class _RepeatingAnimationBoxState extends State<_RepeatingAnimationBox>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 600),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _controller,
      child: const SizedBox(width: 40, height: 40),
    );
  }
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
