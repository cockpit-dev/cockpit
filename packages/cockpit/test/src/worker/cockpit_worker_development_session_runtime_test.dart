import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cockpit/src/application/cockpit_application_service_exception.dart';
import 'package:cockpit/src/application/cockpit_launch_development_session_service.dart';
import 'package:cockpit/src/application/cockpit_app_temp_store.dart';
import 'package:cockpit/src/development/cockpit_development_session_handle.dart';
import 'package:cockpit/src/development/cockpit_development_session_machine_launcher.dart';
import 'package:cockpit/src/development/cockpit_development_session_status.dart';
import 'package:cockpit/src/development/cockpit_flutter_run_machine_client.dart';
import 'package:cockpit/src/development/cockpit_vm_network_profiler.dart';
import 'package:cockpit/src/foundation/cockpit_host_coordinator.dart';
import 'package:cockpit/src/foundation/cockpit_ids.dart';
import 'package:cockpit/src/foundation/cockpit_permissions.dart';
import 'package:cockpit/src/foundation/cockpit_locked_json_store.dart';
import 'package:cockpit/src/infrastructure/cockpit_sdk_environment.dart';
import 'package:cockpit/src/platform/ios/cockpit_ios_device_connection.dart';
import 'package:cockpit/src/remote/cockpit_android_port_forwarder.dart';
import 'package:cockpit/src/remote/cockpit_ios_port_forwarder.dart';
import 'package:cockpit/src/supervisor/cockpit_daemon_discovery.dart';
import 'package:cockpit/src/session/cockpit_flutter_launch_configuration.dart';
import 'package:cockpit/src/session/cockpit_remote_auth_dart_define_file.dart';
import 'package:cockpit/src/session/cockpit_remote_session_handle.dart';
import 'package:cockpit/src/worker/cockpit_worker_development_session_runtime.dart';
import 'package:cockpit/src/worker/cockpit_worker_logger.dart';
import 'package:cockpit/src/worker/cockpit_worker_session_log_store.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('Android launch fails fast when ADB shell is unresponsive', () async {
    final project = await Directory.systemTemp.createTemp(
      'cockpit-worker-android-unresponsive-',
    );
    addTearDown(() => project.delete(recursive: true));
    final entrypoint = File(p.join(project.path, 'cockpit', 'main.dart'));
    await entrypoint.parent.create(recursive: true);
    await entrypoint.writeAsString('void main() {}');
    var forwarded = false;
    final runtime = CockpitWorkerDevelopmentSessionRuntime(
      appTempStore: _appTempStore(project),
      portForwarder: _WorkerRecordingPortForwarder(() => forwarded = true),
      flutterVersionReader: (_) async => '3.44.0',
      androidDeviceProbeRunner: (executable, arguments, {required timeout}) =>
          Future<ProcessResult>.error(
            TimeoutException('adb getprop timed out'),
          ),
    );

    await expectLater(
      runtime.launch(
        CockpitLaunchDevelopmentSessionRequest(
          projectDir: project.path,
          target: 'cockpit/main.dart',
          platform: 'android',
          deviceId: 'emulator-5554',
          sessionPort: 47331,
        ),
      ),
      throwsA(
        isA<CockpitApplicationServiceException>()
            .having((error) => error.code, 'code', 'androidDeviceUnresponsive')
            .having(
              (error) => error.message,
              'message',
              contains('same development session'),
            ),
      ),
    );
    expect(forwarded, isFalse);
  });

  test('early endpoint failure removes the opt-in auth file', () async {
    final project = await Directory.systemTemp.createTemp(
      'cockpit-worker-auth-endpoint-failure-',
    );
    addTearDown(() => project.delete(recursive: true));
    final entrypoint = File(p.join(project.path, 'cockpit', 'main.dart'));
    await entrypoint.parent.create(recursive: true);
    await entrypoint.writeAsString('void main() {}');
    final appTempStore = _appTempStore(project);
    final tokenGenerator = _DevelopmentTokenGenerator();
    final registeredSecrets = <String>[];
    final runtime = CockpitWorkerDevelopmentSessionRuntime(
      appTempStore: appTempStore,
      tokenGenerator: tokenGenerator,
      sensitiveValueRegistrar: registeredSecrets.add,
      flutterVersionReader: (_) async => '3.44.0',
      machineLauncher: CockpitDevelopmentSessionMachineLauncher(
        iosDeviceConnectionResolver: (_) async => null,
      ),
    );

    await expectLater(
      runtime.launch(
        CockpitLaunchDevelopmentSessionRequest(
          projectDir: project.path,
          target: 'cockpit/main.dart',
          platform: 'ios',
          deviceId: 'physical-iphone',
          sessionPort: 47331,
          authenticationEnabled: true,
          authToken: 'worker-dev-auth-token',
        ),
      ),
      throwsA(
        isA<CockpitApplicationServiceException>()
            .having((error) => error.code, 'code', 'flutterLaunchFailed')
            .having(
              (error) => error.message,
              'message',
              contains('Unable to resolve a reachable iOS tunnel address'),
            ),
      ),
    );

    expect(tokenGenerator.byteLengths, <int>[16]);
    expect(registeredSecrets, <String>['worker-dev-auth-token']);
    expect(
      await Directory(
        p.join(appTempStore.root, _DevelopmentTokenGenerator.sessionId),
      ).exists(),
      isFalse,
    );
  });

  test(
    'development launch rejects inconsistent authentication pairs',
    () async {
      final project = await Directory.systemTemp.createTemp(
        'cockpit-worker-launch-pair-',
      );
      addTearDown(() => project.delete(recursive: true));
      final runtime = CockpitWorkerDevelopmentSessionRuntime(
        appTempStore: _appTempStore(project),
      );

      await expectLater(
        runtime.launch(
          const CockpitLaunchDevelopmentSessionRequest(
            projectDir: '/workspace/example',
            platform: 'macos',
            deviceId: 'macos',
            sessionPort: 47331,
            authenticationEnabled: true,
          ),
        ),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'authenticationEnabled requires a non-empty authToken.',
          ),
        ),
      );
      await expectLater(
        runtime.launch(
          const CockpitLaunchDevelopmentSessionRequest(
            projectDir: '/workspace/example',
            platform: 'macos',
            deviceId: 'macos',
            sessionPort: 47331,
            authenticationEnabled: false,
            authToken: 'worker-dev-auth-token',
          ),
        ),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'authToken requires authenticationEnabled to be true.',
          ),
        ),
      );
    },
  );

  test('launch exposes the Flutter machine failure', () async {
    final project = await Directory.systemTemp.createTemp(
      'cockpit-worker-launch-failure-',
    );
    addTearDown(() => project.delete(recursive: true));
    final entrypoint = File(p.join(project.path, 'cockpit', 'main.dart'));
    await entrypoint.parent.create(recursive: true);
    await entrypoint.writeAsString('void main() {}');

    final stdoutController = StreamController<String>();
    final stderrController = StreamController<String>();
    final exitCode = Completer<int>();
    final machineClient = CockpitFlutterRunMachineClient(
      stdoutLines: stdoutController.stream,
      stderrLines: stderrController.stream,
      exitCode: exitCode.future,
      requestWriter: (_) async {},
    );
    addTearDown(() async {
      await stdoutController.close();
      await stderrController.close();
      if (!exitCode.isCompleted) exitCode.complete(0);
      await machineClient.dispose(terminateProcess: false);
    });
    Map<String, String>? launchEnvironment;
    final launcher = CockpitDevelopmentSessionMachineLauncher(
      machineClientStarter:
          ({
            required projectDir,
            required target,
            required deviceId,
            flavor,
            flutterCommand,
            extraArgs = const <String>[],
            environment,
          }) async {
            launchEnvironment = environment;
            scheduleMicrotask(() {
              stderrController.add(
                'Did not find the file passed to '
                '"--dart-define-from-file".',
              );
              exitCode.complete(1);
            });
            return machineClient;
          },
    );
    final runtime = CockpitWorkerDevelopmentSessionRuntime(
      appTempStore: _appTempStore(project),
      machineLauncher: launcher,
      flutterVersionReader: (_) async => '3.32.0',
    );

    await expectLater(
      runtime.launch(
        CockpitLaunchDevelopmentSessionRequest(
          projectDir: project.path,
          target: 'cockpit/main.dart',
          platform: 'macos',
          deviceId: 'macos',
          sessionPort: 47331,
        ),
      ),
      throwsA(
        isA<CockpitApplicationServiceException>()
            .having((error) => error.code, 'code', 'flutterLaunchFailed')
            .having(
              (error) => error.message,
              'message',
              contains('Did not find the file passed to'),
            ),
      ),
    );
    final appTempPath = launchEnvironment!['TMPDIR']!;
    expect(launchEnvironment!['TMP'], appTempPath);
    expect(launchEnvironment!['TEMP'], appTempPath);
    expect(await Directory(appTempPath).exists(), isFalse);
  });

  test('launch forwards the custom flutter command to the machine client and '
      'version reader', () async {
    final project = await Directory.systemTemp.createTemp(
      'cockpit-worker-flutter-command-',
    );
    addTearDown(() => project.delete(recursive: true));
    final entrypoint = File(p.join(project.path, 'cockpit', 'main.dart'));
    await entrypoint.parent.create(recursive: true);
    await entrypoint.writeAsString('void main() {}');

    final stdoutController = StreamController<String>();
    final stderrController = StreamController<String>();
    final exitCode = Completer<int>();
    final machineClient = CockpitFlutterRunMachineClient(
      stdoutLines: stdoutController.stream,
      stderrLines: stderrController.stream,
      exitCode: exitCode.future,
      requestWriter: (_) async {},
    );
    addTearDown(() async {
      await stdoutController.close();
      await stderrController.close();
      if (!exitCode.isCompleted) exitCode.complete(0);
      await machineClient.dispose(terminateProcess: false);
    });

    final versionCommands = <List<String>>[];
    final starterCommands = <List<String>?>[];
    final launcher = CockpitDevelopmentSessionMachineLauncher(
      machineClientStarter:
          ({
            required projectDir,
            required target,
            required deviceId,
            flavor,
            flutterCommand,
            extraArgs = const <String>[],
            environment,
          }) async {
            starterCommands.add(flutterCommand);
            scheduleMicrotask(() => exitCode.complete(1));
            return machineClient;
          },
    );
    final runtime = CockpitWorkerDevelopmentSessionRuntime(
      appTempStore: _appTempStore(project),
      machineLauncher: launcher,
      flutterVersionReader: (command) async {
        versionCommands.add(command);
        return '3.44.0';
      },
    );

    await expectLater(
      runtime.launch(
        CockpitLaunchDevelopmentSessionRequest(
          projectDir: project.path,
          target: 'cockpit/main.dart',
          platform: 'macos',
          deviceId: 'macos',
          sessionPort: 47331,
          launchConfiguration: CockpitFlutterLaunchConfiguration(
            flutterCommand: const <String>['fvm', 'flutter'],
          ),
        ),
      ),
      throwsA(isA<CockpitApplicationServiceException>()),
    );

    expect(versionCommands.single, <String>['fvm', 'flutter']);
    expect(starterCommands.single, <String>['fvm', 'flutter']);
  });

  test(
    'launch sets awaitBootstrap define instead of embedding world JSON',
    () async {
      final project = await Directory.systemTemp.createTemp(
        'cockpit-worker-world-define-',
      );
      addTearDown(() => project.delete(recursive: true));
      final entrypoint = File(p.join(project.path, 'cockpit', 'main.dart'));
      await entrypoint.parent.create(recursive: true);
      await entrypoint.writeAsString('void main() {}');

      final defineFiles = <Map<String, Object?>?>[];
      final awaitBootstrapFlags = <bool>[];
      final launcher = CockpitDevelopmentSessionMachineLauncher(
        machineClientStarter:
            ({
              required projectDir,
              required target,
              required deviceId,
              flavor,
              flutterCommand,
              extraArgs = const <String>[],
              environment,
            }) async {
              awaitBootstrapFlags.add(
                extraArgs.contains(
                  '--dart-define=$cockpitWorldAwaitBootstrapDartDefineName=true',
                ),
              );
              final argument = extraArgs.singleWhere(
                (argument) => argument.startsWith('--dart-define-from-file='),
                orElse: () => '',
              );
              defineFiles.add(
                argument.isEmpty
                    ? null
                    : (jsonDecode(
                                await File(
                                  argument.substring(
                                    '--dart-define-from-file='.length,
                                  ),
                                ).readAsString(),
                              )
                              as Map<Object?, Object?>)
                          .cast<String, Object?>(),
              );
              return _exitingMachineClient();
            },
      );
      final runtime = CockpitWorkerDevelopmentSessionRuntime(
        appTempStore: _appTempStore(project),
        machineLauncher: launcher,
        flutterVersionReader: (_) async => '3.44.0',
      );
      Future<void> launch({
        bool authenticationEnabled = false,
        String authToken = '',
        CockpitWorld? world,
      }) => expectLater(
        runtime.launch(
          CockpitLaunchDevelopmentSessionRequest(
            projectDir: project.path,
            target: 'cockpit/main.dart',
            platform: 'macos',
            deviceId: 'macos',
            sessionPort: 47331,
            authenticationEnabled: authenticationEnabled,
            authToken: authToken,
            world: world,
          ),
        ),
        throwsA(isA<CockpitApplicationServiceException>()),
      );

      await launch(
        authenticationEnabled: true,
        authToken: 'worker-dev-auth-token',
        world: _world,
      );
      await launch(world: _world);
      await launch(
        authenticationEnabled: true,
        authToken: 'worker-dev-auth-token',
      );
      await launch();

      expect(awaitBootstrapFlags, <bool>[true, true, false, false]);
      expect(defineFiles, <Object?>[
        <String, Object?>{
          cockpitRemoteAuthDartDefineName: 'worker-dev-auth-token',
        },
        null,
        <String, Object?>{
          cockpitRemoteAuthDartDefineName: 'worker-dev-auth-token',
        },
        null,
      ]);
    },
  );

  test(
    'runtime recovers a persisted session and detaches without stopping it',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final serverSubscription = server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(<String, Object?>{
            'ok': true,
            if (request.uri.path == '/ready')
              'ready': true
            else
              'path': request.uri.path,
          }),
        );
        await request.response.close();
      });
      addTearDown(() async {
        await serverSubscription.cancel();
        await server.close(force: true);
      });

      final stdoutController = StreamController<String>();
      final stderrController = StreamController<String>();
      final exitCode = Completer<int>();
      final writes = <String>[];
      var closeProcessCalls = 0;
      late final CockpitFlutterRunMachineClient machineClient;
      machineClient = CockpitFlutterRunMachineClient(
        stdoutLines: stdoutController.stream,
        stderrLines: stderrController.stream,
        exitCode: exitCode.future,
        requestWriter: (payload) async {
          writes.add(payload);
          final request = Map<String, Object?>.from(
            (jsonDecode(payload.trim()) as List<Object?>).single!
                as Map<Object?, Object?>,
          );
          final method = request['method'];
          final result = method == 'app.detach'
              ? true
              : <String, Object?>{'code': 0};
          scheduleMicrotask(() {
            stdoutController.add(
              jsonEncode(<Object?>[
                <String, Object?>{'id': request['id'], 'result': result},
              ]),
            );
          });
        },
        closeProcess: () async {
          closeProcessCalls += 1;
        },
      );
      addTearDown(() async {
        await stdoutController.close();
        await stderrController.close();
        if (!exitCode.isCompleted) exitCode.complete(0);
        await machineClient.dispose(terminateProcess: false);
      });

      var attachCalls = 0;
      Map<String, String>? attachEnvironment;
      final runtimeRoot = await Directory.systemTemp.createTemp(
        'cockpit-worker-recovery-',
      );
      addTearDown(() => runtimeRoot.delete(recursive: true));
      final networkProfiler = _RecordingNetworkProfiler();
      final sessionLogStore = CockpitWorkerSessionLogStore(
        root: p.join(runtimeRoot.path, 'session-logs'),
        redactor: CockpitWorkerLogRedactor(),
        permissionHardener: const _NoopPermissionHardener(),
        directorySyncer: const _NoopDirectorySyncer(),
      );
      final coordinator = CockpitHostCoordinator(
        file: File(p.join(runtimeRoot.path, 'leases', 'coord.json')),
        processIdentityProbe: _FakeProcessIdentityProbe(<int, String>{
          pid: 'self-id',
        }),
        currentPid: pid,
      );
      final runtime = CockpitWorkerDevelopmentSessionRuntime(
        appTempStore: _appTempStore(runtimeRoot),
        hostCoordinator: coordinator,
        networkProfiler: networkProfiler,
        sessionLogStore: sessionLogStore,
        machineClientAttacher: (handle, environment) async {
          attachCalls += 1;
          attachEnvironment = environment;
          stdoutController.add(
            '[{"event":"app.start","params":{"appId":"attached-app"}}]',
          );
          await Future<void>.delayed(Duration.zero);
          return machineClient;
        },
      );

      final handle = _persistedHandle(port: server.port);

      final recovered = await runtime.query(handle);
      await sessionLogStore.flush(handle.developmentSessionId);
      expect(recovered.status.state, CockpitDevelopmentSessionState.ready);
      expect(
        recovered.supervisorLogPath,
        sessionLogStore.pathFor(handle.developmentSessionId),
      );
      expect(
        await File(recovered.supervisorLogPath!).readAsString(),
        contains('recovery requested'),
      );
      expect(recovered.handle.appId, 'old-machine-app');
      expect(recovered.handle.remoteSessionHandle?.appId, 'old-machine-app');
      expect(attachCalls, 0);
      expect(networkProfiler.enableCalls, <String>[
        'ds-persisted@ws://127.0.0.1:61234/direct/ws',
      ]);

      final reloadFuture = runtime.reload(
        recovered.handle,
        CockpitDevelopmentReloadMode.hotReload,
      );
      while (attachCalls == 0) {
        await Future<void>.delayed(Duration.zero);
      }
      await Future<void>.delayed(Duration.zero);
      expect(
        writes.any((payload) => payload.contains('"method":"app.restart"')),
        isFalse,
      );
      stdoutController.add('[{"event":"app.started","params":{}}]');
      await Future<void>.delayed(Duration.zero);
      expect(
        writes.any((payload) => payload.contains('"method":"app.restart"')),
        isTrue,
      );
      final reloaded = await reloadFuture;
      expect(attachCalls, 1);
      expect(reloaded.handle.appId, 'attached-app');
      expect(reloaded.handle.remoteSessionHandle?.appId, 'attached-app');
      expect(reloaded.status.state, CockpitDevelopmentSessionState.ready);
      expect(reloaded.handle.reloadGeneration, 4);
      final appTempPath = attachEnvironment!['TMPDIR']!;
      expect(attachEnvironment!['TMP'], appTempPath);
      expect(attachEnvironment!['TEMP'], appTempPath);
      expect(await Directory(appTempPath).exists(), isTrue);
      expect(
        writes.any((payload) => payload.contains('"method":"app.restart"')),
        isTrue,
      );

      await runtime.dispose();
      expect(
        writes.any((payload) => payload.contains('"method":"app.detach"')),
        isTrue,
      );
      expect(closeProcessCalls, 0);
      expect(await Directory(appTempPath).exists(), isTrue);
    },
  );

  test(
    'recovered custom launch blocks reload without touching the app',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final serverSubscription = server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(<String, Object?>{
            'ok': true,
            if (request.uri.path == '/ready')
              'ready': true
            else
              'path': request.uri.path,
          }),
        );
        await request.response.close();
      });
      addTearDown(() async {
        await serverSubscription.cancel();
        await server.close(force: true);
      });

      final stdoutController = StreamController<String>();
      final stderrController = StreamController<String>();
      final exitCode = Completer<int>();
      final writes = <String>[];
      final machineClient = CockpitFlutterRunMachineClient(
        stdoutLines: stdoutController.stream,
        stderrLines: stderrController.stream,
        exitCode: exitCode.future,
        requestWriter: (payload) async {
          writes.add(payload);
        },
      );
      addTearDown(() async {
        await stdoutController.close();
        await stderrController.close();
        if (!exitCode.isCompleted) exitCode.complete(0);
        await machineClient.dispose(terminateProcess: false);
      });

      final runtimeRoot = await Directory.systemTemp.createTemp(
        'cockpit-worker-custom-recovery-',
      );
      addTearDown(() => runtimeRoot.delete(recursive: true));
      final runtime = CockpitWorkerDevelopmentSessionRuntime(
        appTempStore: _appTempStore(runtimeRoot),
        hostCoordinator: CockpitHostCoordinator(
          file: File(p.join(runtimeRoot.path, 'leases', 'coord.json')),
          processIdentityProbe: _FakeProcessIdentityProbe(<int, String>{
            pid: 'self-id',
          }),
          currentPid: pid,
        ),
        machineClientAttacher: (handle, _) async {
          stdoutController.add(
            '[{"event":"app.start","params":{"appId":"attached-app"}}]',
          );
          await Future<void>.delayed(Duration.zero);
          return machineClient;
        },
      );

      final recovered = await runtime.query(
        _persistedHandle(port: server.port, reloadRecoverable: false),
      );
      expect(recovered.status.state, CockpitDevelopmentSessionState.ready);

      await expectLater(
        runtime.reload(
          recovered.handle,
          CockpitDevelopmentReloadMode.hotRestart,
        ),
        throwsA(
          isA<CockpitApplicationServiceException>()
              .having((error) => error.code, 'code', 'reloadNeedsRelaunch')
              .having(
                (error) => error.message,
                'message',
                contains('original custom launch values'),
              ),
        ),
      );
      expect(writes, isEmpty);
      expect(
        (await runtime.query(recovered.handle)).status.state,
        CockpitDevelopmentSessionState.ready,
      );
    },
  );

  test(
    'launch coordinates device leases, reports busy, honors waitDevice/isolated, and releases on failure',
    () async {
      final project = await Directory.systemTemp.createTemp(
        'cockpit-worker-lease-',
      );
      addTearDown(() => project.delete(recursive: true));
      final entrypoint = File(p.join(project.path, 'cockpit', 'main.dart'));
      await entrypoint.parent.create(recursive: true);
      await entrypoint.writeAsString('void main() {}');

      final leaseFile = File(p.join(project.path, 'leases', 'coord.json'));
      const ownerPid = 7171;
      final probe = _FakeProcessIdentityProbe(<int, String>{
        pid: 'self-id',
        ownerPid: 'other-id',
      });
      final owner = CockpitHostCoordinator(
        file: leaseFile,
        processIdentityProbe: probe,
        currentPid: ownerPid,
      );
      final runtimeCoordinator = CockpitHostCoordinator(
        file: leaseFile,
        processIdentityProbe: probe,
        currentPid: pid,
      );

      final held = await owner.acquire(
        resourceKey: 'device:macos:macos-1',
        workspacePath: project.path,
        sessionLabel: 'other-session',
      );
      final runtime = CockpitWorkerDevelopmentSessionRuntime(
        appTempStore: _appTempStore(project),
        hostCoordinator: runtimeCoordinator,
        flutterVersionReader: (_) async => '3.44.0',
        machineLauncher: CockpitDevelopmentSessionMachineLauncher(
          machineClientStarter:
              ({
                required projectDir,
                required target,
                required deviceId,
                flavor,
                flutterCommand,
                extraArgs = const <String>[],
                environment,
              }) async => _exitingMachineClient(),
        ),
      );
      addTearDown(runtime.dispose);

      const request = CockpitLaunchDevelopmentSessionRequest(
        projectDir: '',
        target: 'cockpit/main.dart',
        platform: 'macos',
        deviceId: 'macos-1',
        sessionPort: 47331,
        launchTimeout: Duration(milliseconds: 200),
      );
      final boundRequest = CockpitLaunchDevelopmentSessionRequest(
        projectDir: project.path,
        target: request.target,
        platform: request.platform,
        deviceId: request.deviceId,
        sessionPort: request.sessionPort,
        launchTimeout: request.launchTimeout,
      );

      await expectLater(
        runtime.launch(boundRequest),
        throwsA(
          isA<CockpitApplicationServiceException>().having(
            (e) => e.code,
            'code',
            'deviceBusy',
          ),
        ),
      );

      await expectLater(
        runtime.launch(boundRequest, waitDevice: true),
        throwsA(
          isA<CockpitApplicationServiceException>().having(
            (e) => e.code,
            'code',
            'deviceBusy',
          ),
        ),
      );

      // Isolated skips contention; failed launch still releases cleanly.
      await expectLater(
        runtime.launch(boundRequest, isolated: true),
        throwsA(isA<CockpitApplicationServiceException>()),
      );
      await held.release();

      // Non-isolated failed launch must acquire and release the lease.
      await expectLater(
        runtime.launch(boundRequest),
        throwsA(isA<CockpitApplicationServiceException>()),
      );
      expect(
        await runtimeCoordinator.inspectResource('device:macos:macos-1'),
        isNull,
      );
    },
  );

  test(
    'recovery re-acquires device lease best-effort and releases it on dispose',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        if (request.uri.path == '/ping') {
          request.response.write('{"ok":true}');
        } else if (request.uri.path == '/ready') {
          request.response.write('{"ready":true}');
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });

      final runtimeRoot = await Directory.systemTemp.createTemp(
        'cockpit-worker-recovery-lease-',
      );
      addTearDown(() => runtimeRoot.delete(recursive: true));
      final leaseFile = File(p.join(runtimeRoot.path, 'leases', 'coord.json'));
      final coordinator = CockpitHostCoordinator(
        file: leaseFile,
        processIdentityProbe: _FakeProcessIdentityProbe(<int, String>{
          pid: 'self-id',
        }),
        currentPid: pid,
      );
      final runtime = CockpitWorkerDevelopmentSessionRuntime(
        appTempStore: _appTempStore(runtimeRoot),
        hostCoordinator: coordinator,
      );
      final handle = _persistedHandle(port: server.port);
      await runtime.query(handle);
      final lease = await coordinator.inspectResource('device:macos:macos');
      expect(lease, isNotNull);
      expect(lease!.sessionLabel, handle.developmentSessionId);

      await runtime.dispose();
      expect(await coordinator.inspectResource('device:macos:macos'), isNull);
    },
  );

  test(
    'launch renews device lease during long launch and cancels renewal on failure',
    () async {
      final project = await Directory.systemTemp.createTemp(
        'cockpit-worker-launch-renew-',
      );
      addTearDown(() => project.delete(recursive: true));
      final entrypoint = File(p.join(project.path, 'cockpit', 'main.dart'));
      await entrypoint.parent.create(recursive: true);
      await entrypoint.writeAsString('void main() {}');

      final leaseFile = File(p.join(project.path, 'leases', 'coord.json'));
      final coordinator = CockpitHostCoordinator(
        file: leaseFile,
        processIdentityProbe: _FakeProcessIdentityProbe(<int, String>{
          pid: 'self-id',
        }),
        currentPid: pid,
      );
      DateTime? initialHeartbeat;
      DateTime? renewedHeartbeat;

      final runtime = CockpitWorkerDevelopmentSessionRuntime(
        appTempStore: _appTempStore(project),
        hostCoordinator: coordinator,
        deviceLeaseTtl: const Duration(milliseconds: 800),
        flutterVersionReader: (_) async {
          final first = await coordinator.inspectResource(
            'device:macos:macos-renew',
          );
          initialHeartbeat = first?.heartbeatAtUtc;
          final deadline = DateTime.now().add(const Duration(seconds: 2));
          while (DateTime.now().isBefore(deadline)) {
            await Future<void>.delayed(const Duration(milliseconds: 25));
            final second = await coordinator.inspectResource(
              'device:macos:macos-renew',
            );
            renewedHeartbeat = second?.heartbeatAtUtc;
            if (second == null ||
                (initialHeartbeat != null &&
                    second.heartbeatAtUtc.isAfter(initialHeartbeat!))) {
              break;
            }
          }
          throw StateError('abort-after-renewal');
        },
      );
      addTearDown(runtime.dispose);

      await expectLater(
        runtime.launch(
          CockpitLaunchDevelopmentSessionRequest(
            projectDir: project.path,
            target: 'cockpit/main.dart',
            platform: 'macos',
            deviceId: 'macos-renew',
            sessionPort: 47331,
            launchTimeout: const Duration(seconds: 5),
          ),
        ),
        throwsA(isA<CockpitApplicationServiceException>()),
      );

      expect(initialHeartbeat, isNotNull);
      expect(renewedHeartbeat, isNotNull);
      expect(renewedHeartbeat!.isAfter(initialHeartbeat!), isTrue);
      expect(
        await coordinator.inspectResource('device:macos:macos-renew'),
        isNull,
      );
    },
  );

  test(
    'iOS port forwarder resolves wrapper flutterCommand instead of using flutterCommand.last',
    () async {
      final project = await Directory.systemTemp.createTemp(
        'cockpit-worker-wrapper-cmd-',
      );
      addTearDown(() => project.delete(recursive: true));
      final entrypoint = File(p.join(project.path, 'cockpit', 'main.dart'));
      await entrypoint.parent.create(recursive: true);
      await entrypoint.writeAsString('void main() {}');

      List<String>? seenCommand;
      String? startedIproxyPath;
      final fakeSdk = Directory(p.join(project.path, 'custom-fvm-sdk'));
      final fakeFlutter = File(p.join(fakeSdk.path, 'bin', 'flutter'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('#!/bin/sh\nexit 0\n');
      final fakeIproxy =
          File(
              p.join(
                fakeSdk.path,
                'bin',
                'cache',
                'artifacts',
                'libusbmuxd',
                'iproxy',
              ),
            )
            ..parent.createSync(recursive: true)
            ..writeAsStringSync('#!/bin/sh\nexit 0\n');
      final iosForwarder = CockpitIosPortForwarder(
        processStarter: (executable, arguments, {environment}) async {
          startedIproxyPath = executable;
          throw StateError('stop-after-iproxy-check');
        },
        hostPortAvailabilityChecker: (_) async => true,
      );
      final runtime = CockpitWorkerDevelopmentSessionRuntime(
        appTempStore: _appTempStore(project),
        hostCoordinator: CockpitHostCoordinator(
          file: File(p.join(project.path, 'leases', 'coord.json')),
          processIdentityProbe: _FakeProcessIdentityProbe(<int, String>{
            pid: 'self-id',
          }),
          currentPid: pid,
        ),
        iosPortForwarder: iosForwarder,
        flutterVersionReader: (_) async => '3.44.0',
        flutterRootExecutableResolver: (command, {workingDirectory}) async {
          seenCommand = List<String>.from(command);
          return fakeFlutter.path;
        },
        machineLauncher: CockpitDevelopmentSessionMachineLauncher(
          iosDeviceConnectionResolver: (_) async =>
              const CockpitIosDeviceConnection(
                isPhysical: true,
                tunnelIpAddress: 'fd00::1',
                transportType: 'wired',
              ),
          machineClientStarter:
              ({
                required projectDir,
                required target,
                required deviceId,
                flavor,
                flutterCommand,
                extraArgs = const <String>[],
                environment,
              }) async => _exitingMachineClient(),
        ),
      );
      addTearDown(runtime.dispose);

      await expectLater(
        runtime.launch(
          CockpitLaunchDevelopmentSessionRequest(
            projectDir: project.path,
            target: 'cockpit/main.dart',
            platform: 'ios',
            deviceId: 'physical-iphone',
            sessionPort: 47331,
            launchTimeout: const Duration(milliseconds: 200),
            launchConfiguration: CockpitFlutterLaunchConfiguration(
              flutterCommand: const <String>['fvm', 'flutter'],
            ),
          ),
        ),
        throwsA(isA<Object>()),
      );

      expect(seenCommand, const <String>['fvm', 'flutter']);
      expect(startedIproxyPath, fakeIproxy.resolveSymbolicLinksSync());
    },
  );

  test(
    'iOS Simulator probes and restarts never invoke iproxy while physical iOS devices do',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var prepareRestartCount = 0;
      final serverSubscription = server.listen((request) async {
        if (request.method == 'POST' &&
            request.uri.path == '/prepare-restart') {
          prepareRestartCount += 1;
        }
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(<String, Object?>{
            'ok': true,
            if (request.uri.path == '/ready') 'ready': true,
            if (request.uri.path == '/prepare-restart') 'closing': true,
          }),
        );
        await request.response.close();
      });
      addTearDown(() async {
        await serverSubscription.cancel();
        await server.close(force: true);
      });

      final tempRoot = await Directory.systemTemp.createTemp(
        'cockpit-worker-ios-sim-vs-physical-',
      );
      addTearDown(() => tempRoot.delete(recursive: true));
      final fakeSdk = Directory(p.join(tempRoot.path, 'flutter-sdk'));
      final fakeFlutter = File(p.join(fakeSdk.path, 'bin', 'flutter'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('#!/bin/sh\nexit 0\n');
      File(
          p.join(
            fakeSdk.path,
            'bin',
            'cache',
            'artifacts',
            'libusbmuxd',
            'iproxy',
          ),
        )
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('#!/bin/sh\nexit 0\n');

      final startedArgs = <List<String>>[];
      final startedProcesses = <_FakeIproxyProcess>[];
      final iosForwarder = CockpitIosPortForwarder(
        flutterExecutableResolver: () => fakeFlutter.path,
        hostPortAvailabilityChecker: (_) async => true,
        listenProbe: (_) async {},
        processStarter: (executable, arguments, {environment}) async {
          startedArgs.add(List<String>.from(arguments));
          final process = _FakeIproxyProcess();
          startedProcesses.add(process);
          return process;
        },
      );

      final stdoutController = StreamController<String>();
      final stderrController = StreamController<String>();
      final exitCode = Completer<int>();
      late final CockpitFlutterRunMachineClient machineClient;
      machineClient = CockpitFlutterRunMachineClient(
        stdoutLines: stdoutController.stream,
        stderrLines: stderrController.stream,
        exitCode: exitCode.future,
        requestWriter: (payload) async {
          final request = Map<String, Object?>.from(
            (jsonDecode(payload.trim()) as List<Object?>).single!
                as Map<Object?, Object?>,
          );
          final result = request['method'] == 'app.detach'
              ? true
              : <String, Object?>{'code': 0};
          scheduleMicrotask(() {
            stdoutController.add(
              jsonEncode(<Object?>[
                <String, Object?>{'id': request['id'], 'result': result},
              ]),
            );
          });
        },
        closeProcess: () async {},
      );
      addTearDown(() async {
        await stdoutController.close();
        await stderrController.close();
        if (!exitCode.isCompleted) exitCode.complete(0);
        await machineClient.dispose(terminateProcess: false);
      });

      final runtime = CockpitWorkerDevelopmentSessionRuntime(
        appTempStore: _appTempStore(tempRoot),
        iosPortForwarder: iosForwarder,
        sdkEnvironment: CockpitSdkEnvironment(
          flutterExecutable: fakeFlutter.path,
        ),
        machineClientAttacher: (handle, environment) async {
          stdoutController.add(
            '[{"event":"app.start","params":{"appId":"ios-app"}}]',
          );
          stdoutController.add('[{"event":"app.started","params":{}}]');
          await Future<void>.delayed(Duration.zero);
          return machineClient;
        },
      );
      addTearDown(runtime.dispose);

      CockpitDevelopmentSessionHandle iosHandle({
        required String sessionId,
        required String deviceId,
      }) {
        final remote = CockpitRemoteSessionHandle(
          platform: 'ios',
          deviceId: deviceId,
          projectDir: '/workspace/example',
          target: 'cockpit/main.dart',
          appId: 'old-ios-app',
          platformAppId: 'dev.example.ios',
          host: '127.0.0.1',
          hostPort: server.port,
          devicePort: server.port,
          baseUrl: 'http://127.0.0.1:${server.port}',
          launchedAt: DateTime.utc(2026, 12, 31),
        );
        return CockpitDevelopmentSessionHandle(
          developmentSessionId: sessionId,
          platform: 'ios',
          deviceId: deviceId,
          projectDir: '/workspace/example',
          target: 'cockpit/main.dart',
          appId: 'old-ios-app',
          appBaseUrl: remote.baseUrl,
          supervisorBaseUrl: 'cockpit-worker://development/$sessionId',
          remoteSessionHandle: remote,
          launchedAt: DateTime.utc(2026, 12, 31),
          reloadGeneration: 0,
        );
      }

      const simulatorId = '11111111-2222-3333-4444-555555555555';
      final simulatorHandle = iosHandle(
        sessionId: 'ds-ios-sim',
        deviceId: simulatorId,
      );
      final simulatorRecovered = await runtime.query(simulatorHandle);
      expect(
        simulatorRecovered.status.state,
        CockpitDevelopmentSessionState.ready,
      );
      await runtime.reload(
        simulatorRecovered.handle,
        CockpitDevelopmentReloadMode.hotRestart,
      );
      await runtime.stop(simulatorRecovered.handle);
      expect(prepareRestartCount, 1);
      expect(startedArgs, isEmpty);

      const physicalDeviceId = '00008110-001234567890ABCD';
      final physicalHandle = iosHandle(
        sessionId: 'ds-ios-physical',
        deviceId: physicalDeviceId,
      );
      final physicalRecovered = await runtime.query(physicalHandle);
      expect(
        physicalRecovered.status.state,
        CockpitDevelopmentSessionState.ready,
      );
      expect(startedArgs, hasLength(1));
      expect(startedArgs.single, <String>[
        '${server.port}:${server.port}',
        '--udid',
        physicalDeviceId,
      ]);
      await runtime.stop(physicalRecovered.handle);
      expect(startedProcesses.single.killed, isTrue);
    },
  );
}

final class _FakeIproxyProcess implements Process {
  final Completer<int> _exitCode = Completer<int>();
  bool killed = false;

  @override
  Future<int> get exitCode => _exitCode.future;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    if (!_exitCode.isCompleted) {
      _exitCode.complete(0);
    }
    return true;
  }

  @override
  int get pid => 99999;

  @override
  IOSink get stdin => throw UnimplementedError();

  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();

  @override
  Stream<List<int>> get stdout => const Stream<List<int>>.empty();
}

final class _FakeProcessIdentityProbe implements CockpitProcessIdentityProbe {
  const _FakeProcessIdentityProbe(this._identities);

  final Map<int, String> _identities;

  @override
  Future<String?> readStartIdentity(int pid) async => _identities[pid];
}

final class _DevelopmentTokenGenerator
    implements CockpitTokenGenerator, CockpitResourceIdTokenGenerator {
  static const String sessionId = 'sdevelop001';

  final List<int> byteLengths = <int>[];

  @override
  String nextIdToken() {
    byteLengths.add(16);
    return sessionId.substring(1);
  }

  @override
  String nextToken({int byteLength = 32}) {
    byteLengths.add(byteLength);
    return 'unused-generated-token';
  }
}

/// A machine client whose process exits as soon as it is started.
CockpitFlutterRunMachineClient _exitingMachineClient() {
  final stdoutController = StreamController<String>();
  final stderrController = StreamController<String>();
  final exitCode = Completer<int>();
  final machineClient = CockpitFlutterRunMachineClient(
    stdoutLines: stdoutController.stream,
    stderrLines: stderrController.stream,
    exitCode: exitCode.future,
    requestWriter: (_) async {},
  );
  addTearDown(() async {
    await stdoutController.close();
    await stderrController.close();
    if (!exitCode.isCompleted) exitCode.complete(0);
    await machineClient.dispose(terminateProcess: false);
  });
  scheduleMicrotask(() => exitCode.complete(1));
  return machineClient;
}

final _world = CockpitWorld(
  world: 'relay-degraded',
  http: <CockpitWorldHttpRule>[
    CockpitWorldHttpRule(id: 'health', path: '/sync/health', status: 503),
  ],
);

final class _WorkerRecordingPortForwarder extends CockpitAndroidPortForwarder {
  const _WorkerRecordingPortForwarder(this.onForward);

  final void Function() onForward;

  @override
  Future<int> ensureForwarded({
    required String deviceId,
    required int preferredHostPort,
    required int devicePort,
  }) async {
    onForward();
    return preferredHostPort;
  }
}

CockpitAppTempStore _appTempStore(Directory root) => CockpitAppTempStore(
  root: p.join(root.path, 'app-temp'),
  permissionHardener: const _NoopPermissionHardener(),
);

final class _NoopPermissionHardener implements CockpitPermissionHardener {
  const _NoopPermissionHardener();

  @override
  CockpitPermissionPolicy get policy => CockpitPermissionPolicy.posixOwnerOnly;

  @override
  Future<void> hardenDirectory(Directory directory) async {}

  @override
  Future<void> hardenFile(File file) async {}
}

final class _NoopDirectorySyncer implements CockpitDirectorySyncer {
  const _NoopDirectorySyncer();

  @override
  Future<void> sync(String directoryPath) async {}
}

final class _RecordingNetworkProfiler implements CockpitNetworkProfiler {
  final List<String> enableCalls = <String>[];

  @override
  Future<void> enable({
    required String sessionId,
    required Uri vmServiceUri,
  }) async {
    enableCalls.add('$sessionId@$vmServiceUri');
  }

  @override
  Future<CockpitVmNetworkBodies> readBodies({
    required String sessionId,
    required Uri vmServiceUri,
    required CockpitNetworkEntry entry,
  }) => throw UnimplementedError();
}

CockpitDevelopmentSessionHandle _persistedHandle({
  required int port,
  bool reloadRecoverable = true,
}) {
  final remote = CockpitRemoteSessionHandle(
    platform: 'macos',
    deviceId: 'macos',
    projectDir: '/workspace/example',
    target: 'cockpit/main.dart',
    appId: 'old-machine-app',
    platformAppId: 'dev.example.app',
    processId: 4242,
    host: '127.0.0.1',
    hostPort: port,
    devicePort: port,
    baseUrl: 'http://127.0.0.1:$port',
    launchedAt: DateTime.utc(2026, 8, 7),
  );
  return CockpitDevelopmentSessionHandle(
    developmentSessionId: 'ds-persisted',
    platform: 'macos',
    deviceId: 'macos',
    projectDir: '/workspace/example',
    target: 'cockpit/main.dart',
    appId: 'old-machine-app',
    appBaseUrl: remote.baseUrl,
    supervisorBaseUrl: 'cockpit-worker://development/ds-persisted',
    remoteSessionHandle: remote,
    vmServiceUri: Uri.parse('ws://127.0.0.1:61234/direct/ws'),
    launchedAt: DateTime.utc(2026, 8, 7),
    reloadGeneration: 3,
    reloadRecoverable: reloadRecoverable,
  );
}
