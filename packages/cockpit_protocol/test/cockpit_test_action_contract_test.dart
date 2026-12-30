import 'dart:convert';
import 'dart:io';

import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:json_schema/json_schema.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test(
    'all authored and bound action discriminators round-trip through v2',
    () {
      final schema = JsonSchema.create(
        jsonDecode(_schemaFile().readAsStringSync()),
      );
      expect(
        cockpitTestActionSpecs.keys.toSet(),
        CockpitTestActionKind.values.toSet(),
      );

      for (final kind in CockpitTestActionKind.values) {
        final actionJson = _actionJson(kind);
        final template = CockpitTestActionTemplate.fromJson(
          actionJson,
          path: r'$.steps[0].action',
        );
        final bound = CockpitTestAction.fromJson(
          actionJson,
          path: r'$.steps[0].action',
        );
        expect(template.kind, kind, reason: kind.name);
        expect(template.toJson(), actionJson, reason: kind.name);
        expect(bound.kind, kind, reason: kind.name);
        expect(bound.toJson(), actionJson, reason: kind.name);

        final document = <String, Object?>{
          'schemaVersion': 'cockpit.test/v2',
          'kind': 'case',
          'id': 'action${kind.name}',
          'target': <String, Object?>{
            'platform': 'android',
            'targetKind': 'flutterApp',
            'plane': 'semantic',
          },
          'steps': <Object?>[
            <String, Object?>{
              'stepId': 'execute${kind.name}',
              'action': actionJson,
            },
          ],
        };
        expect(schema.validate(document).isValid, isTrue, reason: kind.name);
        expect(CockpitTestCase.fromJson(document).id, 'action${kind.name}');
      }
    },
  );

  test('secret tokens are accepted only by credential input fields', () {
    final token = CockpitTestSecretToken('opaque-secret-token');
    final input = CockpitTestAction(
      kind: CockpitTestActionKind.enterText,
      values: <CockpitTestActionField, Object?>{
        CockpitTestActionField.text: token,
      },
    );
    expect(input.containsSecret, isTrue);
    expect(input.toJson()['text'], '<secret>');

    expect(
      () => CockpitTestAction(
        kind: CockpitTestActionKind.captureScreenshot,
        values: <CockpitTestActionField, Object?>{
          CockpitTestActionField.artifactName: token,
        },
      ),
      throwsFormatException,
    );
    expect(
      () => CockpitTestAction(
        kind: CockpitTestActionKind.assertText,
        values: <CockpitTestActionField, Object?>{
          CockpitTestActionField.text: token,
        },
      ),
      throwsFormatException,
    );
  });

  test('whole-field variables defer validation until binding', () {
    final schema = JsonSchema.create(
      jsonDecode(_schemaFile().readAsStringSync()),
    );
    final actions = <Map<String, Object?>>[
      <String, Object?>{
        'type': 'setTextEditingValue',
        'text': <String, Object?>{r'$var': 'editedText'},
      },
      <String, Object?>{
        'type': 'setTextEditingValue',
        'selectionStart': <String, Object?>{r'$var': 'selectionStart'},
        'selectionEnd': <String, Object?>{r'$var': 'selectionEnd'},
      },
      <String, Object?>{
        'type': 'panZoom',
        'scale': <String, Object?>{r'$var': 'zoomScale'},
      },
      <String, Object?>{
        'type': 'multiTouch',
        'sequence': <String, Object?>{r'$var': 'touchSequence'},
      },
      <String, Object?>{
        'type': 'sendKeyEvent',
        'keyRequest': <String, Object?>{r'$var': 'keyRequest'},
      },
    ];

    for (final action in actions) {
      final document = _documentFor(action);
      expect(schema.validate(document).isValid, isTrue, reason: '$action');
      expect(
        () => CockpitTestCase.fromJson(document),
        returnsNormally,
        reason: '$action',
      );
    }
  });

  test('gesture timing, pointer, and nested scroll fields round-trip', () {
    final schema = JsonSchema.create(
      jsonDecode(_schemaFile().readAsStringSync()),
    );
    final locator = <String, Object?>{'testId': 'target'};
    final actions = <Map<String, Object?>>[
      <String, Object?>{
        'type': 'doubleTap',
        'locator': locator,
        'intervalMs': 120,
        'deviceKind': 'mouse',
        'buttons': 'secondary',
      },
      <String, Object?>{
        'type': 'drag',
        'locator': locator,
        'dx': 120,
        'dy': 10,
        'durationMs': 300,
        'holdDurationMs': 80,
        'moveEventCount': 12,
        'deviceKind': 'stylus',
        'buttons': 1,
      },
      <String, Object?>{
        'type': 'fling',
        'locator': locator,
        'dx': 0,
        'dy': -240,
        'velocity': 1200,
        'durationMs': 240,
        'moveEventCount': 20,
        'deviceKind': 'touch',
        'buttons': 'primary',
      },
      <String, Object?>{
        'type': 'pinchZoom',
        'locator': locator,
        'scale': 1.5,
        'startSpan': 64,
        'durationMs': 260,
        'moveEventCount': 16,
        'deviceKind': 'trackpad',
      },
      <String, Object?>{
        'type': 'rotate',
        'locator': locator,
        'rotationRadians': 0.5,
        'startSpan': 64,
        'durationMs': 260,
        'moveEventCount': 16,
        'deviceKind': 'touch',
      },
      <String, Object?>{
        'type': 'panZoom',
        'locator': locator,
        'panDx': 20,
        'panDy': -10,
        'durationMs': 180,
        'moveEventCount': 10,
        'deviceKind': 'trackpad',
      },
      <String, Object?>{
        'type': 'scrollUntilVisible',
        'locator': locator,
        'direction': 'down',
        'maxScrolls': 10,
        'durationMs': 220,
        'revealAlignment': 'center',
        'revealOffsetPx': 12,
        'scrollLocator': <String, Object?>{'testId': 'list'},
      },
    ];

    for (final action in actions) {
      final document = _documentFor(action);
      expect(schema.validate(document).isValid, isTrue, reason: '$action');
      final template = CockpitTestActionTemplate.fromJson(
        action,
        path: r'$.steps[0].action',
      );
      expect(template.toJson(), action);
      final bound = CockpitTestAction.fromJson(
        action,
        path: r'$.steps[0].action',
      );
      expect(bound.toJson(), action);
    }
  });

  test('key requests reject unknown fields in the model and schema', () {
    final schema = JsonSchema.create(
      jsonDecode(_schemaFile().readAsStringSync()),
    );
    final action = <String, Object?>{
      'type': 'sendKeyEvent',
      'keyRequest': <String, Object?>{
        'logicalKey': 'Enter',
        'physicalKey': 'Enter',
        'character': '\n',
        'unknownKeyField': true,
      },
    };
    final document = _documentFor(action);

    expect(schema.validate(document).isValid, isFalse);
    expect(() => CockpitTestCase.fromJson(document), throwsFormatException);
  });

  test('assertWorldHits and worldRuleHit validate fields and parity', () {
    final schema = JsonSchema.create(
      jsonDecode(_schemaFile().readAsStringSync()),
    );
    final validActions = <Map<String, Object?>>[
      {'type': 'assertWorldHits', 'assertNoUnmatched': true},
      {'type': 'assertWorldHits', 'ruleId': 'cart-500', 'minHits': 0},
      {
        'type': 'assertWorldHits',
        'ruleId': 'cart-500',
        'minHits': 1,
        'maxHits': 2,
      },
    ];
    for (final action in validActions) {
      final doc = _documentFor(action);
      expect(schema.validate(doc).isValid, isTrue, reason: '$action');
      expect(CockpitTestCase.fromJson(doc), isA<CockpitTestCase>());
    }
    final invalidActions = <Map<String, Object?>>[
      {'type': 'assertWorldHits'},
      {'type': 'assertWorldHits', 'minHits': 1},
      {'type': 'assertWorldHits', 'maxHits': 1},
      {'type': 'assertWorldHits', 'ruleId': 'bad id'},
      {
        'type': 'assertWorldHits',
        'ruleId': 'cart',
        'locator': {'testId': 'x'},
      },
    ];
    for (final action in invalidActions) {
      final doc = _documentFor(action);
      expect(schema.validate(doc).isValid, isFalse, reason: '$action');
      expect(() => CockpitTestCase.fromJson(doc), throwsFormatException);
    }
    expect(
      () => CockpitTestAction.fromJson(const {
        'type': 'assertWorldHits',
        'ruleId': 'cart',
        'minHits': 3,
        'maxHits': 1,
      }, path: r'$.steps[0].action'),
      throwsFormatException,
    );

    final validCondition = <String, Object?>{
      'type': 'waitFor',
      'condition': {'type': 'worldRuleHit', 'ruleId': 'cart', 'minHits': 2},
    };
    expect(schema.validate(_documentFor(validCondition)).isValid, isTrue);
    expect(
      CockpitTestCondition.fromJson(
        validCondition['condition'],
        path: r'$.condition',
      ).ruleId,
      'cart',
    );
    expect(
      schema
          .validate(
            _documentFor({
              'type': 'waitFor',
              'condition': {
                'type': 'worldRuleHit',
                'ruleId': 'cart',
                'minHits': 0,
              },
            }),
          )
          .isValid,
      isFalse,
    );
    expect(
      () => CockpitTestCondition.fromJson(const {
        'type': 'worldRuleHit',
        'ruleId': 'cart',
        'minHits': 0,
      }, path: r'$.condition'),
      throwsFormatException,
    );
  });

  test('stage 3 action contracts validate fields and secrets', () {
    final schema = JsonSchema.create(
      jsonDecode(_schemaFile().readAsStringSync()),
    );
    final token = CockpitTestSecretToken('clipboard-secret');
    final clipboard = CockpitTestAction(
      kind: CockpitTestActionKind.setClipboard,
      values: <CockpitTestActionField, Object?>{
        CockpitTestActionField.text: token,
      },
    );
    expect(clipboard.containsSecret, isTrue);
    expect(clipboard.toJson()['text'], '<secret>');

    final nav = CockpitTestAction.fromJson(const <String, Object?>{
      'type': 'navigate',
      'path': '/tasks/42',
      'query': <String, Object?>{'tab': 'history'},
      'params': <String, Object?>{'readOnly': true},
      'mode': 'push',
    }, path: r'$.steps[0].action');
    expect(nav.value<String>(CockpitTestActionField.path), '/tasks/42');
    expect(nav.value<String>(CockpitTestActionField.navigationMode), 'push');

    expect(
      () => CockpitTestAction.fromJson(const <String, Object?>{
        'type': 'navigate',
        'route': '/tasks/42',
      }, path: r'$.steps[0].action'),
      throwsFormatException,
    );
    expect(
      () => CockpitTestAction.fromJson(const <String, Object?>{
        'type': 'navigate',
        'path': '/tasks/42',
        'mode': 'pop',
      }, path: r'$.steps[0].action'),
      throwsFormatException,
    );
    expect(
      () => CockpitTestAction.fromJson(const <String, Object?>{
        'type': 'assertStyle',
        'locator': <String, Object?>{'testId': 'title'},
        'style': <String, Object?>{},
      }, path: r'$.steps[0].action'),
      throwsFormatException,
    );
    expect(
      () => CockpitTestAction.fromJson(const <String, Object?>{
        'type': 'assertNoRuntimeErrors',
        'ignoreErrorPatterns': <Object?>['[unclosed'],
      }, path: r'$.steps[0].action'),
      throwsFormatException,
    );
    expect(
      () => CockpitTestAction.fromJson(const <String, Object?>{
        'type': 'simulateLifecycle',
        'state': 'suspended',
      }, path: r'$.steps[0].action'),
      throwsFormatException,
    );

    final screenshotV2 = CockpitTestAction.fromJson(const <String, Object?>{
      'type': 'assertScreenshot',
      'baseline': 'baselines/home.png',
      'ignoreRegions': <Object?>[
        <String, Object?>{'x': 0, 'y': 0, 'w': 100, 'h': 24},
        <String, Object?>{'testId': 'statusBar'},
      ],
      'comparisonMode': 'perceptual',
      'captureLayer': 'flutter',
    }, path: r'$.steps[0].action');
    expect(
      screenshotV2.value<String>(CockpitTestActionField.comparisonMode),
      'perceptual',
    );
    expect(
      screenshotV2.value<String>(CockpitTestActionField.captureLayer),
      'flutter',
    );
    expect(
      () => CockpitTestAction.fromJson(const <String, Object?>{
        'type': 'assertScreenshot',
        'baseline': 'baselines/home.png',
        'comparisonMode': 'fuzzy',
      }, path: r'$.steps[0].action'),
      throwsFormatException,
    );

    final describeNs = CockpitTestAction.fromJson(const <String, Object?>{
      'type': 'describeApp',
      'namespaces': <Object?>['auth', 'cart'],
    }, path: r'$.steps[0].action');
    expect(
      describeNs.value<List<Object?>>(CockpitTestActionField.namespaces),
      <Object?>['auth', 'cart'],
    );
    expect(
      () => CockpitTestAction.fromJson(const <String, Object?>{
        'type': 'describeApp',
        'namespaces': <Object?>[''],
      }, path: r'$.steps[0].action'),
      throwsFormatException,
    );

    expect(
      schema
          .validate(
            _documentFor(<String, Object?>{
              'type': 'assertScreenshot',
              'baseline': 'baselines/home.png',
              'ignoreRegions': <Object?>[
                <String, Object?>{'x': 0, 'y': 0, 'w': 100, 'h': 24},
                <String, Object?>{'testId': 'statusBar'},
              ],
              'comparisonMode': 'perceptual',
              'captureLayer': 'flutter',
            }),
          )
          .isValid,
      isTrue,
    );
    expect(
      schema
          .validate(
            _documentFor(<String, Object?>{
              'type': 'describeApp',
              'namespaces': <Object?>['auth', 'cart'],
            }),
          )
          .isValid,
      isTrue,
    );
    expect(
      schema
          .validate(
            _documentFor(<String, Object?>{
              'type': 'describeApp',
              'namespaces': <Object?>[''],
            }),
          )
          .isValid,
      isFalse,
    );
    expect(
      schema
          .validate(
            _documentFor(<String, Object?>{
              'type': 'waitFor',
              'condition': <String, Object?>{
                'type': 'runtimeEvent',
                'name': 'order.completed',
                'where': <String, Object?>{'status': 'ok'},
              },
            }),
          )
          .isValid,
      isTrue,
    );
    expect(
      schema
          .validate(
            _documentFor(<String, Object?>{
              'type': 'waitFor',
              'condition': <String, Object?>{
                'type': 'runtimeEvent',
                'name': '   ',
              },
            }),
          )
          .isValid,
      isFalse,
    );
    expect(
      schema
          .validate(
            _documentFor(<String, Object?>{
              'type': 'navigate',
              'path': '/tasks/42',
              'mode': 'pop',
            }),
          )
          .isValid,
      isFalse,
    );
    expect(
      schema
          .validate(
            _documentFor(<String, Object?>{
              'type': 'assertStyle',
              'locator': <String, Object?>{'testId': 'title'},
              'style': <String, Object?>{},
            }),
          )
          .isValid,
      isFalse,
    );
    expect(
      schema
          .validate(
            _documentFor(<String, Object?>{
              'type': 'simulateLifecycle',
              'state': 'suspended',
            }),
          )
          .isValid,
      isFalse,
    );
  });
}

Map<String, Object?> _documentFor(Map<String, Object?> action) =>
    <String, Object?>{
      'schemaVersion': 'cockpit.test/v2',
      'kind': 'case',
      'id': 'actionCase',
      'target': <String, Object?>{
        'platform': 'android',
        'targetKind': 'flutterApp',
        'plane': 'semantic',
      },
      'variables': <String, Object?>{
        'editedText': <String, Object?>{
          'source': 'input',
          'type': 'string',
          'required': true,
        },
        'selectionStart': <String, Object?>{
          'source': 'input',
          'type': 'integer',
          'required': true,
        },
        'selectionEnd': <String, Object?>{
          'source': 'input',
          'type': 'integer',
          'required': true,
        },
        'zoomScale': <String, Object?>{
          'source': 'input',
          'type': 'number',
          'required': true,
        },
        'touchSequence': <String, Object?>{
          'source': 'input',
          'type': 'json',
          'required': true,
        },
        'keyRequest': <String, Object?>{
          'source': 'input',
          'type': 'json',
          'required': true,
        },
      },
      'steps': <Object?>[
        <String, Object?>{'stepId': 'executeAction', 'action': action},
      ],
    };

Map<String, Object?> _actionJson(CockpitTestActionKind kind) {
  final locator = <String, Object?>{'testId': 'target'};
  return switch (kind) {
    CockpitTestActionKind.tap => <String, Object?>{
      'type': kind.name,
      'locator': locator,
      'activation': 'semantic',
    },
    CockpitTestActionKind.hover => <String, Object?>{
      'type': kind.name,
      'locator': locator,
    },
    CockpitTestActionKind.wheel => <String, Object?>{
      'type': kind.name,
      'locator': locator,
      'dx': 0,
      'dy': 120,
    },
    CockpitTestActionKind.longPress => <String, Object?>{
      'type': kind.name,
      'locator': locator,
      'durationMs': 500,
    },
    CockpitTestActionKind.doubleTap ||
    CockpitTestActionKind.focusTextInput ||
    CockpitTestActionKind.increase ||
    CockpitTestActionKind.decrease ||
    CockpitTestActionKind.dismiss => <String, Object?>{
      'type': kind.name,
      'locator': locator,
    },
    CockpitTestActionKind.enterText => <String, Object?>{
      'type': kind.name,
      'locator': locator,
      'text': '  preserved text  ',
    },
    CockpitTestActionKind.eraseText => <String, Object?>{
      'type': kind.name,
      'locator': locator,
      'characters': 4,
    },
    CockpitTestActionKind.copyText => <String, Object?>{
      'type': kind.name,
      'locator': locator,
    },
    CockpitTestActionKind.pasteText => <String, Object?>{
      'type': kind.name,
      'locator': locator,
    },
    CockpitTestActionKind.setTextEditingValue => <String, Object?>{
      'type': kind.name,
      'locator': locator,
      'text': 'edited',
      'selectionStart': 0,
      'selectionEnd': 6,
    },
    CockpitTestActionKind.sendTextInputAction => <String, Object?>{
      'type': kind.name,
      'inputAction': 'done',
    },
    CockpitTestActionKind.sendKeyEvent ||
    CockpitTestActionKind.sendKeyDownEvent ||
    CockpitTestActionKind.sendKeyUpEvent => <String, Object?>{
      'type': kind.name,
      'keyRequest': <String, Object?>{'logicalKey': 'Enter'},
    },
    CockpitTestActionKind.drag => <String, Object?>{
      'type': kind.name,
      'locator': locator,
      'dx': 0,
      'dy': 120,
      'durationMs': 300,
    },
    CockpitTestActionKind.fling => <String, Object?>{
      'type': kind.name,
      'locator': locator,
      'dx': 0,
      'dy': -200,
      'velocity': 1200,
    },
    CockpitTestActionKind.swipe => <String, Object?>{
      'type': kind.name,
      'locator': locator,
      'direction': 'up',
      'distance': 0.5,
      'durationMs': 250,
    },
    CockpitTestActionKind.pinchZoom => <String, Object?>{
      'type': kind.name,
      'locator': locator,
      'scale': 2,
    },
    CockpitTestActionKind.rotate => <String, Object?>{
      'type': kind.name,
      'locator': locator,
      'rotationRadians': 0.5,
    },
    CockpitTestActionKind.panZoom => <String, Object?>{
      'type': kind.name,
      'locator': locator,
      'panDx': 20,
      'panDy': -10,
      'scale': 1.2,
    },
    CockpitTestActionKind.multiTouch => <String, Object?>{
      'type': kind.name,
      'locator': locator,
      'sequence': <String, Object?>{
        'steps': <Object?>[
          <String, Object?>{
            'pointer': 0,
            'phase': 'down',
            'atMs': 0,
            'dx': 0,
            'dy': 0,
          },
          <String, Object?>{
            'pointer': 0,
            'phase': 'up',
            'atMs': 100,
            'dx': 10,
            'dy': 10,
          },
        ],
      },
    },
    CockpitTestActionKind.scrollUntilVisible => <String, Object?>{
      'type': kind.name,
      'locator': locator,
      'direction': 'down',
      'maxScrolls': 10,
      'durationMs': 200,
      'revealAlignment': 'nearest',
    },
    CockpitTestActionKind.back ||
    CockpitTestActionKind.dismissKeyboard ||
    CockpitTestActionKind.clearNetworkActivity => <String, Object?>{
      'type': kind.name,
    },
    CockpitTestActionKind.showOnScreen => <String, Object?>{
      'type': kind.name,
      'locator': locator,
      'revealAlignment': 'center',
    },
    CockpitTestActionKind.waitForNetworkIdle ||
    CockpitTestActionKind.waitForUiIdle => <String, Object?>{
      'type': kind.name,
      'quietMs': 400,
    },
    CockpitTestActionKind.waitFor => <String, Object?>{
      'type': kind.name,
      'condition': <String, Object?>{
        'type': 'visible',
        'locator': locator,
        'expected': true,
      },
    },
    CockpitTestActionKind.assertVisible => <String, Object?>{
      'type': kind.name,
      'locator': locator,
      'expected': true,
    },
    CockpitTestActionKind.assertText => <String, Object?>{
      'type': kind.name,
      'locator': locator,
      'text': '^Ready',
      'matchMode': 'regex',
    },
    CockpitTestActionKind.assertStyle => <String, Object?>{
      'type': kind.name,
      'locator': locator,
      'style': <String, Object?>{'fontSize': 16, 'color': '#FF112233'},
    },
    CockpitTestActionKind.assertNoRuntimeErrors => <String, Object?>{
      'type': kind.name,
      'includeWarnings': true,
      'ignoreErrorPatterns': <Object?>['^debug:'],
    },
    CockpitTestActionKind.navigate => <String, Object?>{
      'type': kind.name,
      'path': '/tasks/42',
      'query': <String, Object?>{'tab': 'history'},
      'params': <String, Object?>{'readOnly': true},
      'mode': 'push',
    },
    CockpitTestActionKind.openDeepLink => <String, Object?>{
      'type': kind.name,
      'url': 'myapp://tasks/42?tab=history',
    },
    CockpitTestActionKind.simulateLifecycle => <String, Object?>{
      'type': kind.name,
      'state': 'memoryPressure',
    },
    CockpitTestActionKind.setClipboard => <String, Object?>{
      'type': kind.name,
      'text': 'copied text',
    },
    CockpitTestActionKind.assertScreenshot => <String, Object?>{
      'type': kind.name,
      'locator': locator,
      'baseline': 'baselines/home.png',
      'pixelTolerance': 0.1,
      'maxDifferingPixelRatio': 0.01,
      'artifactName': 'home',
      'captureOptions': <String, Object?>{
        'profile': 'flutterPreferred',
        'allowFallback': false,
      },
    },
    CockpitTestActionKind.assertWorldHits => <String, Object?>{
      'type': kind.name,
      'ruleId': 'cart-500',
      'minHits': 1,
      'maxHits': 3,
      'assertNoUnmatched': true,
    },
    CockpitTestActionKind.travel => <String, Object?>{
      'type': kind.name,
      'route': <Object?>[
        <String, Object?>{'latitude': 31.2304, 'longitude': 121.4737},
        <String, Object?>{'latitude': 31.231, 'longitude': 121.474},
      ],
      'intervalMs': 100,
    },
    CockpitTestActionKind.system => <String, Object?>{
      'type': kind.name,
      'name': 'activateWindow',
      'parameters': const <String, Object?>{},
    },
    CockpitTestActionKind.captureScreenshot => <String, Object?>{
      'type': kind.name,
      'artifactName': 'acceptanceScreenshot',
      'captureOptions': <String, Object?>{
        'includeSnapshot': true,
        'allowFallback': false,
      },
    },
    CockpitTestActionKind.collectSnapshot => <String, Object?>{
      'type': kind.name,
      'snapshotOptions': <String, Object?>{'profile': 'live', 'maxTargets': 20},
    },
    CockpitTestActionKind.describeApp => <String, Object?>{'type': kind.name},
    CockpitTestActionKind.appAction => <String, Object?>{
      'type': kind.name,
      'action': 'setLocale',
      'arguments': const <String, Object?>{'locale': 'zh_Hant_TW'},
    },
  };
}

File _schemaFile() {
  final direct = File(p.join('schema', 'cockpit.test.v2.schema.json'));
  if (direct.existsSync()) return direct;
  return File(
    p.join(
      'packages',
      'cockpit_protocol',
      'schema',
      'cockpit.test.v2.schema.json',
    ),
  );
}
