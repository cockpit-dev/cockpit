import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit/src/world/cockpit_world_restart_record.dart';
import 'package:flutter_test/flutter_test.dart';

// Keep Flutter >=3.32.0 compatibility while asserting effective TickerMode.
// ignore: deprecated_member_use
bool _effectiveTickerMode(BuildContext context) => TickerMode.of(context);

void main() {
  late Directory tempDir;
  HttpOverrides? originalOverrides;

  setUp(() {
    originalOverrides = HttpOverrides.current;
    HttpOverrides.global = _RealHttpOverrides();
    tempDir = Directory.systemTemp.createTempSync('cockpit-bootstrap-it-');
  });

  tearDown(() {
    FlutterCockpit.dispose();
    HttpOverrides.global = originalOverrides;
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets(
    'cold-start bootstrap gate accepts world before runApp, writes sentinel, '
    'skips wait on hot restart, and flips to ready on the same port',
    (tester) async {
      const launchId = 'bootstrap-launch-1';
      final config = FlutterCockpitConfig(
        remoteSession: const CockpitRemoteSessionConfiguration(
          enabled: true,
          port: 0,
          launchId: launchId,
        ),
        httpNetworkObserver: const CockpitHttpNetworkObserverConfiguration(),
        worldRestart: FlutterCockpitWorldRestartConfiguration(
          directory: tempDir.path,
          awaitBootstrap: true,
          bootstrapTimeout: const Duration(seconds: 5),
        ),
      );

      final world = CockpitWorld(
        world: 'cold-start-world',
        http: <CockpitWorldHttpRule>[
          CockpitWorldHttpRule(
            id: 'cfg',
            path: '/api/config',
            status: 200,
            json: const <String, Object?>{'bootstrapped': true},
          ),
        ],
      );

      late FlutterCockpitBinding binding;
      late int port;
      await tester.runAsync(() async {
        final initFuture = FlutterCockpit.ensureInitialized(config);

        // Wait until the binding-owned bootstrap server binds its port.
        final deadline = DateTime.now().add(const Duration(seconds: 2));
        while (FlutterCockpit.isInitialized == false ||
            FlutterCockpit.binding.remoteSessionBaseUri == null) {
          if (DateTime.now().isAfter(deadline)) {
            fail('Bootstrap server did not start in time.');
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }

        binding = FlutterCockpit.binding;
        final baseUri = binding.remoteSessionBaseUri!;
        port = baseUri.port;

        final readyBefore = await _getJson(baseUri.resolve('/ready'));
        expect(readyBefore['ready'], isFalse);
        expect(readyBefore['phase'], 'bootstrapping');

        final healthBefore = await _getJson(baseUri.resolve('/health'));
        expect(healthBefore['phase'], 'bootstrapping');

        final applied = await _postJson(
          baseUri.resolve('/world/apply'),
          world.toJson(),
        );
        expect(applied['active'], isTrue);
        expect(applied['world'], 'cold-start-world');

        final released = await _postJson(
          baseUri.resolve('/bootstrap/release'),
          const <String, Object?>{},
        );
        expect(released['released'], isTrue);

        await initFuture;

        final record = CockpitWorldRestartRecord.open(
          launchId: launchId,
          directory: tempDir.path,
        )!;
        expect(await record.hasBootstrappedSentinel(), isTrue);
      });

      final rootKey = GlobalKey<FlutterCockpitRootState>();
      await tester.pumpWidget(
        FlutterCockpitApp(
          config: config,
          rootKey: rootKey,
          child: const MaterialApp(home: Scaffold(body: Text('Ready App'))),
        ),
      );
      await tester.pump();

      expect(rootKey.currentState!.remoteSessionBaseUri?.port, port);

      await tester.runAsync(() async {
        final baseUri = binding.remoteSessionBaseUri!;
        final readyAfter = await _getJson(baseUri.resolve('/ready'));
        expect(readyAfter['ready'], isTrue);
        expect(readyAfter['phase'], 'ready');
        expect(readyAfter['supportsInAppControl'], isTrue);

        final healthAfter = await _getJson(baseUri.resolve('/health'));
        expect(healthAfter['phase'], isNull); // omitted when 'ready'
        expect(
          (healthAfter['world']! as Map<Object?, Object?>)['world'],
          'cold-start-world',
        );
      });

      // Simulate Hot Restart with the same launchId: sentinel skips the 5s wait.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        FlutterCockpit.dispose();

        final stopwatch = Stopwatch()..start();
        final restarted = await FlutterCockpit.ensureInitialized(config);
        stopwatch.stop();

        expect(stopwatch.elapsedMilliseconds, lessThan(200));
        expect(restarted.worldController.activeWorld, world);
        expect(restarted.remoteSessionBaseUri, isNotNull);
      });
    },
  );

  testWidgets(
    'wires environment scope, capture-scoped freeze, fixtures, custom '
    'extension transport, and captured-body endpoint through FlutterCockpitRoot',
    (tester) async {
      final events = <String>[];
      final extTransport = _RecordingWorldTransport('demoExt', events);
      final extension = _DemoExtension(extTransport);
      final observer = CockpitHttpNetworkObserver(retainCapturedBodies: true);
      final rootKey = GlobalKey<FlutterCockpitRootState>();

      var lastTickerEnabled = false;
      MediaQueryData? lastMediaQuery;
      Locale? lastLocale;

      final config = FlutterCockpitConfig(
        remoteSession: const CockpitRemoteSessionConfiguration(
          enabled: true,
          autoStart: false,
          port: 0,
        ),
        networkObserver: observer,
        worldFixtures: <CockpitWorldFixtureHandler>[
          CockpitWorldFixtureHandler(
            name: 'seedCart',
            apply: (args) => events.add('fixture:apply:${args['items']}'),
            teardown: () => events.add('fixture:teardown'),
          ),
        ],
      );

      await tester.pumpWidget(
        FlutterCockpitApp(
          config: config,
          rootKey: rootKey,
          child: ValueListenableBuilder<CockpitEnvironmentOverride>(
            valueListenable: FlutterCockpit.environment,
            builder: (context, env, _) {
              lastLocale = env.locale;
              return MaterialApp(
                home: Builder(
                  builder: (innerContext) {
                    lastMediaQuery = MediaQuery.of(innerContext);
                    lastTickerEnabled = _effectiveTickerMode(innerContext);
                    return const Scaffold(body: Text('World App'));
                  },
                ),
              );
            },
          ),
        ),
      );
      await tester.pump();

      final disposeExt = FlutterCockpit.registerExtension(extension);
      addTearDown(disposeExt);

      expect(
        FlutterCockpit.worldController.supportedTransports,
        containsAll(<String>[
          'http',
          'ws',
          'environment',
          'fixtures',
          'demoExt',
        ]),
      );

      final world = CockpitWorld(
        world: 'integrated-world',
        environment: CockpitWorldEnvironment(
          brightness: 'dark',
          locale: 'zh-Hans-CN',
          textScale: 1.5,
          freezeAnimationsOnCapture: true,
        ),
        fixtures: <CockpitWorldFixture>[
          CockpitWorldFixture(
            name: 'seedCart',
            arguments: const <String, Object?>{'items': 3},
          ),
        ],
        extensions: const <String, Object?>{
          'demoExt': <String, Object?>{'mode': 'stub'},
        },
      );

      final applied = await FlutterCockpit.worldController.apply(
        world,
        persist: false,
      );
      await tester.pump();

      expect(applied.state.active, isTrue);
      expect(
        events,
        containsAll(<String>['fixture:apply:3', 'ext:apply:stub']),
      );
      expect(lastMediaQuery?.platformBrightness, Brightness.dark);
      expect(lastMediaQuery?.textScaler, const TextScaler.linear(1.5));
      expect(lastLocale?.toLanguageTag(), 'zh-Hans-CN');
      // Tickers remain active during normal navigation/rendering even when
      // freezeAnimationsOnCapture is enabled.
      expect(lastTickerEnabled, isTrue);

      // Capture-scoped freeze toggles TickerMode strictly inside capture window.
      bool? tickerDuringCapture;
      await FlutterCockpit.binding.environmentWorldTransport
          .runWithCaptureFreeze(() async {
            await tester.pump();
            tickerDuringCapture = lastTickerEnabled;
          });
      await tester.pump();
      expect(tickerDuringCapture, isFalse);
      expect(lastTickerEnabled, isTrue);

      // Verify GET /network/captured-body works end-to-end over the live server.
      await tester.runAsync(() async {
        final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => upstream.close(force: true));
        upstream.listen((request) async {
          request.response.headers.contentType = ContentType.json;
          request.response.write('{"hello":"captured"}');
          await request.response.close();
        });

        final client = observer.createHttpClient(null);
        addTearDown(() => client.close(force: true));
        final req = await client.getUrl(
          Uri.parse('http://127.0.0.1:${upstream.port}/payload'),
        );
        final res = await req.close();
        await res.drain<void>();

        final entry = observer.snapshot().entries.last;
        final baseUri = await rootKey.currentState!.waitForRemoteSession();
        expect(baseUri, isNotNull);

        final captured = await _getJson(
          baseUri!.resolve(
            '/network/captured-body?requestId=${entry.requestId}',
          ),
        );
        expect(captured['requestId'], entry.requestId);
        expect(captured['responseBody'], '{"hello":"captured"}');
      });

      await FlutterCockpit.worldController.clear(persist: false);
      expect(events, containsAll(<String>['fixture:teardown', 'ext:clear']));
    },
  );

  testWidgets(
    'default CockpitHttpNetworkObserverConfiguration retains captured bodies for /network/captured-body',
    (tester) async {
      final server = await tester.runAsync(() async {
        final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        s.listen((request) async {
          request.response
            ..headers.contentType = ContentType.json
            ..write('{"hello":"captured"}');
          await request.response.close();
        });
        return s;
      });
      addTearDown(() => server!.close(force: true));

      final config = FlutterCockpitConfig(
        remoteSession: const CockpitRemoteSessionConfiguration(
          enabled: true,
          autoStart: false,
          port: 0,
        ),
        httpNetworkObserver: const CockpitHttpNetworkObserverConfiguration(),
      );
      final rootKey = GlobalKey<FlutterCockpitRootState>();
      await tester.pumpWidget(
        FlutterCockpitApp(
          config: config,
          rootKey: rootKey,
          child: const MaterialApp(home: Scaffold(body: Text('Net'))),
        ),
      );
      await tester.pump();

      await tester.runAsync(() async {
        final observer = FlutterCockpit.binding.httpNetworkObserver!;
        expect(observer.retainCapturedBodies, isTrue);
        expect(observer.maxCapturedBodyBytes, 1 << 20);
        expect(observer.maxCapturedBodyEntries, 64);

        final client = observer.createHttpClient(null);
        final res = await (await client.getUrl(
          Uri.parse('http://127.0.0.1:${server!.port}/probe'),
        )).close();
        await utf8.decoder.bind(res).join();
        client.close(force: true);

        final baseUri = await rootKey.currentState!.waitForRemoteSession();
        expect(baseUri, isNotNull);
        final body = await _getJson(
          baseUri!.resolve('/network/captured-body?requestId=1'),
        );
        expect(body['responseBody'], '{"hello":"captured"}');
      });
    },
  );
}

final class _DemoExtension extends CockpitAppExtension {
  const _DemoExtension(this._transport);

  final CockpitWorldTransport _transport;

  @override
  String get id => 'test.demoExt';

  @override
  List<CockpitWorldTransport> get worldTransports => <CockpitWorldTransport>[
    _transport,
  ];
}

final class _RecordingWorldTransport implements CockpitWorldTransport {
  _RecordingWorldTransport(this.id, this._events);

  @override
  final String id;
  final List<String> _events;
  int _hits = 0;

  @override
  Future<void> apply(CockpitWorld? world, CockpitWorldAssetStore assets) async {
    final payload = world?.extensions[id];
    if (payload == null) {
      _events.add('ext:clear');
      return;
    }
    _hits += 1;
    final map = payload as Map<Object?, Object?>;
    _events.add('ext:apply:${map['mode']}');
  }

  @override
  List<CockpitWorldRuleState> get ruleStates => _hits == 0
      ? const <CockpitWorldRuleState>[]
      : <CockpitWorldRuleState>[
          CockpitWorldRuleState(id: 'demo', transport: id, hits: _hits),
        ];

  @override
  int get unmatchedCount => 0;

  @override
  Future<void> dispose() async {}
}

Future<Map<String, Object?>> _getJson(Uri uri) async {
  final client = _realHttpClient();
  try {
    final request = await client.getUrl(uri);
    final response = await request.close();
    final body = await utf8.decoder.bind(response).join();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException(
        'GET $uri failed with ${response.statusCode}: $body',
        uri: uri,
      );
    }
    return Map<String, Object?>.from(jsonDecode(body) as Map<Object?, Object?>);
  } finally {
    client.close(force: true);
  }
}

Future<Map<String, Object?>> _postJson(
  Uri uri,
  Map<String, Object?> payload,
) async {
  final client = _realHttpClient();
  try {
    final request = await client.postUrl(uri);
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(payload));
    final response = await request.close();
    final body = await utf8.decoder.bind(response).join();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException(
        'POST $uri failed with ${response.statusCode}: $body',
        uri: uri,
      );
    }
    return Map<String, Object?>.from(jsonDecode(body) as Map<Object?, Object?>);
  } finally {
    client.close(force: true);
  }
}

HttpClient _realHttpClient() =>
    HttpOverrides.runWithHttpOverrides(HttpClient.new, _RealHttpOverrides());

final class _RealHttpOverrides extends HttpOverrides {}
