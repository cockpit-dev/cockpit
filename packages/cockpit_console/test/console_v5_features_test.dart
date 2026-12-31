import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:acpd/acpd.dart';
import 'package:cockpit_console/i18n/console_localization.dart';
import 'package:cockpit_console/i18n/strings.g.dart';
import 'package:cockpit_console/src/providers/agent_presets.dart';
import 'package:cockpit_console/src/providers/core_providers.dart';
import 'package:cockpit_console/src/providers/preferences_store.dart';
import 'package:cockpit_console/src/providers/session_monitor_models.dart';
import 'package:cockpit_console/src/theme/console_theme.dart';
import 'package:cockpit_console/src/ui/screens/settings_screen.dart';
import 'package:cockpit_console/src/ui/widgets/interaction_recorder_views.dart';
import 'package:cockpit_console/src/ui/widgets/run_report_and_diff_view.dart';
import 'package:cockpit_console/src/ui/widgets/session_monitor_detail.dart';
import 'package:cockpit_console/src/ui/widgets/session_monitor_network_view.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

void main() {
  setUpAll(initializeConsoleLocalization);
  setUp(() => LocaleSettings.setLocaleSync(AppLocale.en));

  group('ACP presets and Cockpit MCP auto-attach', () {
    test('uses valid ACP subcommands and adapters for built-in presets', () {
      expect(findAgentPreset('claude')?.command, 'claude-agent-acp');
      expect(findAgentPreset('claude')?.args, isEmpty);
      expect(findAgentPreset('codex')?.command, 'codex-acp');
      expect(findAgentPreset('codex')?.args, isEmpty);
      expect(findAgentPreset('gemini')?.command, 'gemini');
      expect(findAgentPreset('gemini')?.args, <String>['--experimental-acp']);
      expect(findAgentPreset('cline')?.command, 'cline');
      expect(findAgentPreset('cline')?.args, <String>['--acp']);
      expect(findAgentPreset('opencode')?.command, 'opencode');
      expect(findAgentPreset('opencode')?.args, <String>['acp']);
    });

    test('withCockpitMcpServer attaches once and removes cleanly', () {
      const custom = McpServerStdio(
        name: 'custom-tools',
        command: 'custom-mcp',
        args: <String>[],
      );
      final attached = withCockpitMcpServer(const <McpServer>[
        custom,
      ], enabled: true);
      expect(attached.map((server) => server.name), <String>[
        cockpitMcpServerName,
        'custom-tools',
      ]);
      final cockpitServer = attached.first as McpServerStdio;
      expect(cockpitServer.command, 'cockpit');
      expect(cockpitServer.args, <String>['serve-mcp']);

      final deduped = withCockpitMcpServer(attached, enabled: true);
      expect(deduped, hasLength(2));

      final removed = withCockpitMcpServer(attached, enabled: false);
      expect(removed.map((server) => server.name), <String>['custom-tools']);
    });
  });

  group('SettingsScreen and daemon policy', () {
    testWidgets('updates theme, font scale, sidebar, and daemon policy', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1100, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final store = PreferencesStore.inMemory();
      final container = ProviderContainer(
        overrides: [preferencesProvider.overrideWith((ref) async => store)],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        TranslationProvider(
          child: UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: ConsoleTheme.build(Brightness.light),
              home: const Scaffold(body: SettingsScreen()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Settings'), findsOneWidget);
      expect(
        container.read(daemonProvider).authorizationMode,
        CockpitAuthorizationMode.restricted,
      );

      await tester.ensureVisible(find.text('Full access (YOLO)'));
      await tester.tap(find.text('Full access (YOLO)'));
      await tester.pump();
      expect(
        container.read(daemonProvider).authorizationMode,
        CockpitAuthorizationMode.yolo,
      );

      await tester.tap(
        find.byKey(const ValueKey('settings-sidebar-collapsed')),
      );
      await tester.pump();
      expect(container.read(sidebarCollapsedProvider), isTrue);

      await tester.tap(find.text('Light'));
      await tester.pump();
      expect(container.read(themeProvider), ThemeMode.light);

      await tester.tap(find.byKey(const ValueKey('settings-auto-attach-mcp')));
      await tester.pumpAndSettle();
      expect(store.autoAttachCockpitMcp, isFalse);
    });
  });

  group('Runs report and dual-image comparison', () {
    test(
      'pairs baseline and actual screenshot artifacts with optional diff',
      () {
        final baseline = _artifact('a1', 'screens/home-baseline.png');
        final actual = _artifact('a2', 'screens/home-actual.png');
        final diff = _artifact('a3', 'screens/home-diff.png');
        final single = _artifact('a4', 'screens/other.png');

        final pairs = findScreenshotComparisonPairs(<CockpitArtifactResource>[
          baseline,
          actual,
          diff,
          single,
        ]);
        expect(pairs, hasLength(1));
        expect(pairs.single.baseline.artifactId, 'a1');
        expect(pairs.single.actual.artifactId, 'a2');
        expect(pairs.single.diff?.artifactId, 'a3');
      },
    );

    test('computes real pixel diff PNG and changed ratio', () async {
      final basePng = await _solidPng(const Color(0xFF000000));
      final samePng = await _solidPng(const Color(0xFF000000));
      final changedPng = await _solidPng(const Color(0xFFFFFFFF));

      final identical = await computeImageDiffPng(basePng, samePng);
      expect(identical, isNotNull);
      expect(identical!.changedFraction, 0.0);

      final different = await computeImageDiffPng(basePng, changedPng);
      expect(different, isNotNull);
      expect(different!.changedFraction, 1.0);
    });

    testWidgets('DualImageDiffView switches across all four modes', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1100, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final baseline = _artifact('a1', 'home-baseline.png');
      final actual = _artifact('a2', 'home-actual.png');
      final baseBytes = (await tester.runAsync(
        () => _solidPng(const Color(0xFF102030)),
      ))!;
      final actualBytes = (await tester.runAsync(
        () => _solidPng(const Color(0xFF304050)),
      ))!;
      final diffBytes = (await tester.runAsync(
        () => _solidPng(const Color(0xFFFF2D95)),
      ))!;
      final diffArtifact = _artifact('a3', 'home-diff.png');

      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            theme: ConsoleTheme.build(Brightness.dark),
            home: Scaffold(
              body: DualImageDiffView(
                imageArtifacts: <CockpitArtifactResource>[
                  baseline,
                  actual,
                  diffArtifact,
                ],
                initialPairs: findScreenshotComparisonPairs([
                  baseline,
                  actual,
                  diffArtifact,
                ]),
                loadBytes: (artifact) async => switch (artifact.artifactId) {
                  'a1' => baseBytes,
                  'a2' => actualBytes,
                  _ => diffBytes,
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Side by side'), findsOneWidget);
      await tester.tap(find.text('Curtain'));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('dual-image-diff-slider')),
        findsOneWidget,
      );

      await tester.tap(find.text('Onion skin'));
      await tester.pump();
      expect(find.text('Opacity'), findsOneWidget);

      await tester.tap(find.text('Diff'));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('dual-image-diff-slider')),
        findsNothing,
      );
    });
  });

  group('Session Monitor World and Extensions surfaces', () {
    testWidgets('shows active world header badge, rules, and extensions', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1100, 1400));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final session = MonitoredSession(
        key: const SessionMonitorKey(workspaceId: 'ws-1', sessionId: 's-1'),
        projectPath: '/workspace/demo',
        projectName: 'demo',
        targetId: 't-1',
        platform: 'macos',
        deviceId: 'mac',
        targetKind: CockpitTargetKind.flutterApp,
        entrypoint: 'cockpit/main.dart',
        flavor: null,
        appId: 'demo.app',
        state: 'ready',
        lastSeenAt: DateTime.utc(2026, 12, 30),
        appReachable: true,
        bridgeReachable: true,
        worldName: 'relay-degraded',
        worldHitCount: 3,
      );
      const detail = SessionMonitorDetail(
        identity: <String, Object?>{
          'status': <String, Object?>{'state': 'ready'},
        },
        world: <String, Object?>{
          'active': true,
          'world': 'relay-degraded',
          'unmatchedPolicy': 'passthrough',
          'unmatchedCount': 1,
          'transports': <String>['http', 'ws'],
          'rules': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'health-503',
              'transport': 'http',
              'hits': 3,
              'times': 5,
            },
          ],
        },
        extensions: <String, Object?>{
          'extensions': <Map<String, Object?>>[
            <String, Object?>{'id': 'demo.ext'},
          ],
          'worldTransports': <String>['custom-rpc'],
          'stateNamespaces': <Map<String, Object?>>[
            <String, Object?>{'namespace': 'cart'},
          ],
          'actions': <String>['seedDemo'],
          'routes': <Map<String, Object?>>[
            <String, Object?>{'name': 'home', 'path': '/'},
          ],
        },
      );

      await tester.pumpWidget(
        TranslationProvider(
          child: UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: ConsoleTheme.build(Brightness.dark),
              home: Scaffold(
                body: SessionMonitorDetailPane(
                  session: session,
                  detail: detail,
                  section: SessionMonitorSection.overview,
                  onSectionSelected: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const ValueKey('session-world-badge')), findsOneWidget);
      expect(find.text('World: relay-degraded · 3 hits'), findsOneWidget);
      expect(find.text('http:health-503 · 3/5'), findsOneWidget);
      expect(find.text('seedDemo'), findsOneWidget);
      expect(find.text('custom-rpc'), findsOneWidget);
    });

    testWidgets('network view shows WORLD badge and unmatched hints', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1100, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final session = MonitoredSession(
        key: const SessionMonitorKey(workspaceId: 'ws-1', sessionId: 's-1'),
        projectPath: '/workspace/demo',
        projectName: 'demo',
        targetId: 't-1',
        platform: 'macos',
        deviceId: 'mac',
        targetKind: CockpitTargetKind.flutterApp,
        entrypoint: 'cockpit/main.dart',
        flavor: null,
        appId: 'demo.app',
        state: 'ready',
        lastSeenAt: DateTime.utc(2026, 12, 30),
      );
      const detail = SessionMonitorDetail(
        network: <String, Object?>{
          'source': 'observer',
          'summary': <String, Object?>{
            'totalEntryCount': 1,
            'failureCount': 0,
            'inFlightCount': 0,
          },
          'entries': <Map<String, Object?>>[
            <String, Object?>{
              'requestId': 'req-1',
              'method': 'GET',
              'uri': 'https://api.example.test/health',
              'statusCode': 503,
              'state': 'complete',
              'durationMs': 12,
              'world': <String, Object?>{
                'world': 'relay-degraded',
                'ruleId': 'health-503',
                'mode': 'reply',
              },
              'unmatchedHints': <Map<String, Object?>>[
                <String, Object?>{
                  'ruleId': 'alt-rule',
                  'mismatchField': 'method',
                },
              ],
            },
          ],
        },
      );

      await tester.pumpWidget(
        TranslationProvider(
          child: UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: ConsoleTheme.build(Brightness.dark),
              home: Scaffold(
                body: SessionNetworkView(session: session, detail: detail),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('WORLD'), findsOneWidget);
      expect(
        find.text('Answered by World "relay-degraded" · rule health-503'),
        findsOneWidget,
      );
      expect(find.text('World near-miss: alt-rule: method'), findsOneWidget);
    });
  });

  group('Recorder 2.0 export pane', () {
    testWidgets('switches between Case YAML and World YAML previews', (
      tester,
    ) async {
      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            theme: ConsoleTheme.build(Brightness.dark),
            home: Scaffold(
              body: SizedBox(
                width: 420,
                height: 480,
                child: InteractionRecorderExportPane(
                  document: 'schemaVersion: cockpit.test/v2\nkind: case\n',
                  worldDocument:
                      'schemaVersion: cockpit.world/v1\nworld: demo\n',
                  worldFileName: 'demo.world.yaml',
                  generatedAssertionCount: 2,
                  canExport: true,
                  exporting: false,
                  fileName: 'demo.case.yaml',
                  onExport: () {},
                ),
              ),
            ),
          ),
        ),
      );

      expect(find.text('2 assertions'), findsOneWidget);
      expect(find.textContaining('cockpit.test/v2'), findsOneWidget);
      expect(
        find.text('Replay: cockpit verify demo.case.yaml'),
        findsOneWidget,
      );

      await tester.tap(find.text('World YAML'));
      await tester.pump();
      expect(find.textContaining('cockpit.world/v1'), findsOneWidget);
      expect(find.text('Copy world YAML'), findsOneWidget);
    });
  });
}

CockpitArtifactResource _artifact(String id, String relativePath) =>
    CockpitArtifactResource(
      artifactId: id,
      workspaceId: 'ws-1',
      runId: 'run-1',
      kind: 'evidence.screenshot',
      relativePath: relativePath,
      mediaType: 'image/png',
      sizeBytes: 64,
      sha256: 'a' * 64,
      createdAt: DateTime.utc(2026, 12, 30),
      downloadUrl: '/api/v2/runs/run-1/artifacts/$id',
    );

Future<Uint8List> _solidPng(Color color) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(const Rect.fromLTWH(0, 0, 2, 2), Paint()..color = color);
  final picture = recorder.endRecording();
  final image = await picture.toImage(2, 2);
  picture.dispose();
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}
