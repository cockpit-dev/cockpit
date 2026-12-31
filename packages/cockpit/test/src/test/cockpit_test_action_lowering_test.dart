import 'package:cockpit/src/test/cockpit_test_action_lowerer.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

import '../support/cockpit_test_action_samples.dart';

void main() {
  const flutterLowerer = CockpitTestActionLowerer();
  const systemLowerer = CockpitTestActionLowerer.system();
  final capabilities = _capabilities();

  test('every V2 action lowers exhaustively through its declared backend', () {
    for (final kind in CockpitTestActionKind.values) {
      final usesSystemBackend = kind == CockpitTestActionKind.system;
      final requestedPlane = usesSystemBackend
          ? CockpitTestPlane.native
          : CockpitTestPlane.semantic;
      final result = (usesSystemBackend ? systemLowerer : flutterLowerer).lower(
        action: sampleBoundAction(kind),
        commandId: 'command-${kind.name}',
        timeoutMs: 5000,
        requestedPlane: requestedPlane,
        capabilities: capabilities,
      );
      if (kind == CockpitTestActionKind.assertWorldHits) {
        expect(result.isSuccess, isFalse, reason: kind.name);
        expect(
          result.error?.code,
          CockpitTestErrorCode.unsupportedAction,
          reason: kind.name,
        );
        continue;
      }
      expect(
        result.isSuccess,
        isTrue,
        reason: '${kind.name}: ${result.error?.message}',
      );
      expect(
        result.value?.command.commandType.name,
        kind.name,
        reason: kind.name,
      );
      expect(result.value?.actualPlane, requestedPlane);
    }
  });

  test('capture options lower without losing authored fields', () {
    final command = flutterLowerer
        .lower(
          action: sampleBoundAction(CockpitTestActionKind.captureScreenshot),
          commandId: 'capture',
          timeoutMs: 5000,
          requestedPlane: CockpitTestPlane.semantic,
          capabilities: capabilities,
        )
        .value!
        .command;

    expect(command.screenshotRequest?.toJson(), <String, Object?>{
      'reason': 'assertion_failure',
      'name': 'acceptanceScreenshot',
      'includeSnapshot': true,
      'attachToStep': false,
      'snapshotOptions': <String, Object?>{
        'profile': 'live',
        'maxTargets': 25,
        'maxAncestorsPerTarget': 0,
        'maxPropertiesPerTarget': 0,
        'includeStyleDetails': false,
        'includeDiagnosticProperties': false,
        'artifact': 'inline',
        'includeRebuildActivity': false,
        'maxRebuildEntries': 8,
        'includeNetworkActivity': false,
        'maxNetworkEntries': 8,
        'networkQuery': <String, Object?>{'onlyFailures': false},
        'includeRuntimeActivity': false,
        'maxRuntimeEntries': 8,
        'runtimeQuery': <String, Object?>{'onlyErrors': false},
        'includeAccessibilitySummary': false,
        'maxAccessibilityEntries': 8,
      },
      'profile': 'diagnostic',
      'allowFallback': false,
    });
  });

  test('idle actions normalize the authored quiet window', () {
    for (final lowerer in <CockpitTestActionLowerer>[
      flutterLowerer,
      systemLowerer,
    ]) {
      final command = lowerer
          .lower(
            action: sampleBoundAction(CockpitTestActionKind.waitForUiIdle),
            commandId: 'wait-for-idle',
            timeoutMs: 5000,
            requestedPlane: lowerer.backend == CockpitTestActionBackend.flutter
                ? CockpitTestPlane.semantic
                : CockpitTestPlane.native,
            capabilities: capabilities,
          )
          .value!
          .command;

      expect(command.parameters['quietWindowMs'], 400);
      expect(command.parameters, isNot(contains('quietMs')));
    }
  });

  test('uiIdle and networkIdle conditions lower quietWindowMs', () {
    for (final kind in const <CockpitTestConditionKind>[
      CockpitTestConditionKind.uiIdle,
      CockpitTestConditionKind.networkIdle,
    ]) {
      final lowered = flutterLowerer.lowerCondition(
        condition: CockpitTestCondition(kind: kind, quietMs: 350),
        commandId: 'cond-${kind.name}',
        timeoutMs: 5000,
        requestedPlane: CockpitTestPlane.semantic,
        capabilities: capabilities,
      );
      expect(lowered.isSuccess, isTrue, reason: kind.name);
      expect(
        lowered.value?.command.parameters['quietWindowMs'],
        350,
        reason: kind.name,
      );
      expect(
        lowered.value?.command.parameters,
        isNot(contains('quietMs')),
        reason: kind.name,
      );
    }
  });

  test('runtimeEvent condition lowers to waitFor with name and where', () {
    final lowered = flutterLowerer.lowerCondition(
      condition: CockpitTestCondition(
        kind: CockpitTestConditionKind.runtimeEvent,
        eventName: 'order.saved',
        where: const <String, Object?>{'status': 'ok'},
      ),
      commandId: 'wait-event',
      timeoutMs: 5000,
      requestedPlane: CockpitTestPlane.semantic,
      capabilities: capabilities,
    );
    expect(lowered.isSuccess, isTrue);
    expect(lowered.value?.command.commandType, CockpitCommandType.waitFor);
    expect(lowered.value?.command.parameters, const <String, Object?>{
      'name': 'order.saved',
      'where': <String, Object?>{'status': 'ok'},
    });
  });

  test('stage 3 assertScreenshot and describeApp fields survive lowering', () {
    final screenshot = flutterLowerer
        .lower(
          action: CockpitTestAction.fromJson(const <String, Object?>{
            'type': 'assertScreenshot',
            'baseline': 'baselines/home.png',
            'ignoreRegions': <Object?>[
              <String, Object?>{'x': 0, 'y': 0, 'w': 100, 'h': 24},
              <String, Object?>{'testId': 'statusBar'},
            ],
            'comparisonMode': 'perceptual',
            'captureLayer': 'flutter',
          }, path: r'$.action'),
          commandId: 'shot-v2',
          timeoutMs: 5000,
          requestedPlane: CockpitTestPlane.semantic,
          capabilities: capabilities,
        )
        .value!
        .command;
    expect(screenshot.parameters['comparisonMode'], 'perceptual');
    expect(screenshot.parameters['captureLayer'], 'flutter');
    expect(screenshot.parameters['ignoreRegions'], hasLength(2));

    final describe = flutterLowerer
        .lower(
          action: CockpitTestAction.fromJson(const <String, Object?>{
            'type': 'describeApp',
            'namespaces': <Object?>['auth', 'cart'],
          }, path: r'$.action'),
          commandId: 'describe-ns',
          timeoutMs: 5000,
          requestedPlane: CockpitTestPlane.semantic,
          capabilities: capabilities,
        )
        .value!
        .command;
    expect(describe.parameters['namespaces'], <Object?>['auth', 'cart']);
  });

  test('gesture parameters survive lowering without default coercion', () {
    final actions = <Map<String, Object?>>[
      <String, Object?>{
        'type': 'doubleTap',
        'locator': <String, Object?>{'testId': 'target'},
        'intervalMs': 120,
        'deviceKind': 'mouse',
        'buttons': 'secondary',
      },
      <String, Object?>{
        'type': 'drag',
        'locator': <String, Object?>{'testId': 'target'},
        'dx': 20,
        'dy': 10,
        'durationMs': 300,
        'holdDurationMs': 80,
        'moveEventCount': 12,
        'deviceKind': 'stylus',
        'buttons': 2,
      },
      <String, Object?>{
        'type': 'scrollUntilVisible',
        'locator': <String, Object?>{'text': 'Result'},
        'direction': 'down',
        'maxScrolls': 8,
        'durationMs': 180,
        'revealAlignment': 'center',
        'revealOffsetPx': 16,
        'scrollLocator': <String, Object?>{'testId': 'results'},
      },
    ];

    for (final source in actions) {
      final action = CockpitTestAction.fromJson(source, path: r'$.action');
      final command = flutterLowerer
          .lower(
            action: action,
            commandId: 'advanced-${action.kind.name}',
            timeoutMs: 5000,
            requestedPlane: CockpitTestPlane.semantic,
            capabilities: capabilities,
          )
          .value!
          .command;
      if (source.containsKey('durationMs') || source['type'] == 'fling') {
        expect(command.parameters, containsPair('durationMs', isNotNull));
      }
      for (final key in <String>[
        'intervalMs',
        'holdDurationMs',
        'moveEventCount',
        'deviceKind',
        'buttons',
        'revealOffsetPx',
        'scrollLocator',
      ]) {
        if (source.containsKey(key)) {
          expect(command.parameters, contains(key), reason: key);
        }
      }
    }
  });

  test('fling keeps an explicitly authored duration', () {
    final action = CockpitTestAction.fromJson(<String, Object?>{
      'type': 'fling',
      'locator': <String, Object?>{'testId': 'target'},
      'dx': 0,
      'dy': -200,
      'velocity': 1200,
      'durationMs': 400,
    }, path: r'$.action');
    final command = flutterLowerer
        .lower(
          action: action,
          commandId: 'explicit-fling-duration',
          timeoutMs: 5000,
          requestedPlane: CockpitTestPlane.semantic,
          capabilities: capabilities,
        )
        .value!
        .command;
    expect(command.parameters['durationMs'], 400);
  });

  test('control-flow conditions lower to one-shot probes', () {
    final condition = CockpitTestCondition(
      kind: CockpitTestConditionKind.visible,
      locator: CockpitTestLocator(testId: 'save-button'),
    );
    final probe = flutterLowerer
        .lowerCondition(
          condition: condition,
          commandId: 'condition-probe',
          timeoutMs: 500,
          requestedPlane: CockpitTestPlane.semantic,
          capabilities: capabilities,
          probe: true,
        )
        .value!
        .command;
    final wait = flutterLowerer
        .lowerCondition(
          condition: condition,
          commandId: 'condition-wait',
          timeoutMs: 5000,
          requestedPlane: CockpitTestPlane.semantic,
          capabilities: capabilities,
        )
        .value!
        .command;

    expect(probe.parameters['probe'], isTrue);
    expect(wait.parameters, isNot(contains('probe')));
  });

  test('unsupported planes, locators, and lossy gestures fail explicitly', () {
    final nativePlane = flutterLowerer.lower(
      action: sampleBoundAction(CockpitTestActionKind.back),
      commandId: 'native',
      timeoutMs: 1000,
      requestedPlane: CockpitTestPlane.native,
      capabilities: capabilities,
    );
    expect(nativePlane.error?.code, CockpitTestErrorCode.unsupportedAction);

    for (final strategy in <CockpitTestLocatorStrategy>[
      CockpitTestLocatorStrategy.nativeId,
      CockpitTestLocatorStrategy.coordinate,
      CockpitTestLocatorStrategy.visual,
    ]) {
      final action = CockpitTestAction(
        kind: CockpitTestActionKind.tap,
        locator: _locator(strategy),
      );
      final result = flutterLowerer.lower(
        action: action,
        commandId: 'locator-${strategy.name}',
        timeoutMs: 1000,
        requestedPlane: CockpitTestPlane.semantic,
        capabilities: capabilities,
      );
      expect(
        result.error?.code,
        CockpitTestErrorCode.unsupportedLocator,
        reason: strategy.name,
      );
    }

    final swipe = CockpitTestAction.fromJson(<String, Object?>{
      'type': 'swipe',
      'locator': <String, Object?>{'testId': 'target'},
      'direction': 'up',
      'distance': 0.1,
    }, path: r'$.action');
    final swipeResult = flutterLowerer.lower(
      action: swipe,
      commandId: 'lossy-swipe',
      timeoutMs: 1000,
      requestedPlane: CockpitTestPlane.semantic,
      capabilities: capabilities,
    );
    expect(swipeResult.error?.code, CockpitTestErrorCode.unsupportedAction);
  });

  test('a single unsupported fallback blocks the full locator', () {
    final action = CockpitTestAction(
      kind: CockpitTestActionKind.tap,
      locator: CockpitTestLocator(
        testId: 'primary',
        fallbacks: <CockpitTestLocator>[
          CockpitTestLocator(visual: 'template.png'),
        ],
      ),
    );
    final result = flutterLowerer.lower(
      action: action,
      commandId: 'fallback',
      timeoutMs: 1000,
      requestedPlane: CockpitTestPlane.semantic,
      capabilities: capabilities,
    );
    expect(result.error?.code, CockpitTestErrorCode.unsupportedLocator);
  });

  test('Flutter lowers supported locator signals as one intersection', () {
    final result = flutterLowerer.lower(
      action: CockpitTestAction(
        kind: CockpitTestActionKind.tap,
        locator: CockpitTestLocator(
          text: 'Save',
          label: 'Save task',
          testId: 'save-button',
          type: 'FilledButton',
        ),
      ),
      commandId: 'conjunctive-locator',
      timeoutMs: 1000,
      requestedPlane: CockpitTestPlane.semantic,
      capabilities: capabilities,
    );

    expect(result.value?.command.locator?.signalMap, <String, String>{
      'key': 'save-button',
      'tooltip': 'Save task',
      'text': 'Save',
      'type': 'FilledButton',
    });
  });

  test('Flutter lowers role locator constraints natively', () {
    final result = flutterLowerer.lower(
      action: CockpitTestAction(
        kind: CockpitTestActionKind.tap,
        locator: CockpitTestLocator(role: 'button', text: 'Save'),
      ),
      commandId: 'role-locator',
      timeoutMs: 1000,
      requestedPlane: CockpitTestPlane.semantic,
      capabilities: capabilities,
    );

    expect(result.isSuccess, isTrue, reason: result.error?.message);
    expect(
      result.value?.command.locator,
      const CockpitLocator(role: 'button', text: 'Save'),
    );
    expect(result.value?.command.locator?.signalMap, <String, String>{
      'text': 'Save',
      'role': 'button',
    });
  });

  test('Flutter label lowering preserves tooltip match modes over wire', () {
    final result = flutterLowerer.lower(
      action: CockpitTestAction(
        kind: CockpitTestActionKind.tap,
        locator: CockpitTestLocator(
          label: 'Open dashboard',
          matchMode: CockpitTextMatchMode.contains,
        ),
      ),
      commandId: 'semantic-label',
      timeoutMs: 1000,
      requestedPlane: CockpitTestPlane.semantic,
      capabilities: capabilities,
    );

    final locator = result.value!.command.locator!;
    expect(locator.signalMap, <String, String>{'tooltip': 'Open dashboard'});
    expect(locator.matchMode, CockpitTextMatchMode.contains);
    expect(CockpitLocator.fromJson(locator.toJson()), locator);
  });
}

CockpitCapabilities _capabilities() => CockpitCapabilities(
  platform: 'android',
  transportType: 'inApp',
  supportsInAppControl: true,
  supportsFlutterViewCapture: true,
  supportsNativeScreenCapture: false,
  supportsHostAutomation: false,
  supportedCommands: CockpitCommandType.values,
  supportedLocatorStrategies: CockpitLocatorKind.values,
);

CockpitTestLocator _locator(
  CockpitTestLocatorStrategy strategy,
) => switch (strategy) {
  CockpitTestLocatorStrategy.coordinate => CockpitTestLocator(x: 0.5, y: 0.5),
  CockpitTestLocatorStrategy.visual => CockpitTestLocator(
    visual: 'template.png',
    threshold: 0.9,
  ),
  CockpitTestLocatorStrategy.text => CockpitTestLocator(text: 'target'),
  CockpitTestLocatorStrategy.label => CockpitTestLocator(label: 'target'),
  CockpitTestLocatorStrategy.nativeId => CockpitTestLocator(nativeId: 'target'),
  CockpitTestLocatorStrategy.testId => CockpitTestLocator(testId: 'target'),
  CockpitTestLocatorStrategy.role => CockpitTestLocator(role: 'target'),
  CockpitTestLocatorStrategy.type => CockpitTestLocator(type: 'target'),
  CockpitTestLocatorStrategy.path => CockpitTestLocator(path: 'target'),
};
