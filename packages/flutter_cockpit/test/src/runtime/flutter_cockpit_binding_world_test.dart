import 'dart:convert';
import 'dart:io';

import 'package:flutter_cockpit/flutter_cockpit_flutter.dart';
import 'package:flutter_cockpit/src/world/cockpit_world_restart_record.dart';
import 'package:flutter_test/flutter_test.dart';

final _launched = CockpitWorld(
  world: 'launched',
  http: <CockpitWorldHttpRule>[CockpitWorldHttpRule(id: 'a', path: '/a')],
);

final _recorded = CockpitWorld(
  world: 'recorded',
  http: <CockpitWorldHttpRule>[CockpitWorldHttpRule(id: 'b', path: '/b')],
);

void main() {
  late Directory directory;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('cockpit-binding-world-');
  });

  tearDown(() {
    if (directory.existsSync()) {
      directory.deleteSync(recursive: true);
    }
  });

  FlutterCockpitConfiguration config({
    String launchWorld = '',
    String launchId = 'launch-1',
    String initialRouteName = '/',
  }) => FlutterCockpitConfiguration(
    initialRouteName: initialRouteName,
    httpNetworkObserver: const CockpitHttpNetworkObserverConfiguration(),
    remoteSession: CockpitRemoteSessionConfiguration(
      enabled: true,
      launchId: launchId,
    ),
    worldRestart: FlutterCockpitWorldRestartConfiguration(
      launchWorld: launchWorld,
      directory: directory.path,
    ),
  );

  test('keeps live HTTP observer when unrelated configuration changes', () {
    final binding = FlutterCockpitBinding(config());
    final original = binding.networkObserver! as CockpitHttpNetworkObserver;
    expect(original.world, isNotNull);

    binding.updateConfiguration(config(initialRouteName: '/next'));
    expect(identical(binding.networkObserver, original), isTrue);

    binding.dispose();
    expect(original.world, isNull);
  });

  test('clears old observer world reference when replaced', () {
    final binding = FlutterCockpitBinding(config());
    addTearDown(binding.dispose);

    final oldObserver = binding.networkObserver! as CockpitHttpNetworkObserver;
    final replacement = CockpitHttpNetworkObserver();
    binding.updateConfiguration(
      config().copyWith(networkObserver: replacement),
    );
    expect(oldObserver.world, isNull);
    expect(replacement.world, isNotNull);
  });

  test(
    'persists launchWorld and yields to restart record on hot restart',
    () async {
      final launchJson = jsonEncode(_launched.toJson());
      final fresh = FlutterCockpitBinding(config(launchWorld: launchJson));
      addTearDown(fresh.dispose);

      final record = CockpitWorldRestartRecord.open(
        launchId: 'launch-1',
        directory: directory.path,
      )!;
      expect(record.exists, isTrue);
      expect(record.world, _launched);

      record.write(_recorded);
      final restarted = FlutterCockpitBinding(config(launchWorld: launchJson));
      addTearDown(restarted.dispose);
      await Future<void>.delayed(Duration.zero);
      expect(restarted.worldController.activeWorld, _recorded);

      record.write(null);
      final cleared = FlutterCockpitBinding(config(launchWorld: launchJson));
      addTearDown(cleared.dispose);
      await Future<void>.delayed(Duration.zero);
      expect(cleared.worldController.activeWorld, isNull);
    },
  );

  test('worldRestart survives public FlutterCockpitConfig round-trip', () {
    const configuration = FlutterCockpitConfiguration(
      worldRestart: FlutterCockpitWorldRestartConfiguration(
        launchWorld: '{"world":"relay-degraded"}',
        directory: 'records',
      ),
    );
    final public = FlutterCockpitConfig.fromRuntimeConfiguration(configuration);
    expect(public.worldRestart, configuration.worldRestart);
    expect(public.toRuntimeConfiguration(), configuration);
    expect(public.copyWith(), public);
    expect(configuration.copyWith(), configuration);
    expect(
      configuration.copyWith(
        worldRestart: const FlutterCockpitWorldRestartConfiguration(),
      ),
      isNot(configuration),
    );
  });

  test(
    'binding omits http and ws transports for a custom network observer',
    () {
      final binding = FlutterCockpitBinding(
        FlutterCockpitConfiguration(networkObserver: _SilentObserver()),
      );
      addTearDown(binding.dispose);

      expect(
        binding.worldController.supportedTransports,
        isNot(contains('http')),
      );
      expect(
        binding.worldController.supportedTransports,
        isNot(contains('ws')),
      );
      expect(
        binding.worldController.supportedTransports,
        containsAll(<String>['environment', 'fixtures']),
      );
    },
  );

  test(
    'replaceTransport clears old transport, applies active world to new transport, '
    'and dispose clears activeWorld and appliedAt',
    () async {
      final first = _RecordingTransport('custom');
      final second = _RecordingTransport('custom');
      final controller = CockpitWorldController(
        transports: <CockpitWorldTransport>[first],
      );
      final world = CockpitWorld(
        world: 'hot-swap',
        extensions: const <String, Object?>{
          'custom': <String, Object?>{'enabled': true},
        },
      );

      await controller.apply(world);
      expect(first.applied, <CockpitWorld?>[world]);
      expect(second.applied, isEmpty);
      expect(controller.state.appliedAt, isNotNull);

      await controller.replaceTransport(second);
      expect(first.applied, <CockpitWorld?>[world, null]);
      expect(second.applied, <CockpitWorld?>[world]);
      expect(controller.activeWorld, world);

      await controller.dispose();
      expect(controller.activeWorld, isNull);
      expect(controller.state.active, isFalse);
      expect(controller.state.appliedAt, isNull);
    },
  );
}

final class _RecordingTransport implements CockpitWorldTransport {
  _RecordingTransport(this.id);

  @override
  final String id;
  final List<CockpitWorld?> applied = <CockpitWorld?>[];

  @override
  Future<void> apply(CockpitWorld? world, CockpitWorldAssetStore assets) async {
    applied.add(world);
  }

  @override
  List<CockpitWorldRuleState> get ruleStates => const <CockpitWorldRuleState>[];

  @override
  int get unmatchedCount => 0;

  @override
  Future<void> dispose() async {}
}

final class _SilentObserver implements CockpitNetworkObserver {
  @override
  CockpitNetworkSnapshot snapshot({
    int maxEntries = 10,
    CockpitNetworkQuery query = const CockpitNetworkQuery(),
  }) => const CockpitNetworkSnapshot(
    totalEntryCount: 0,
    failureCount: 0,
    entries: <CockpitNetworkEntry>[],
  );

  @override
  Future<bool> waitForIdle({
    Duration quietWindow = const Duration(milliseconds: 150),
    Duration timeout = const Duration(seconds: 2),
  }) async => true;

  @override
  void clear() {}
}
