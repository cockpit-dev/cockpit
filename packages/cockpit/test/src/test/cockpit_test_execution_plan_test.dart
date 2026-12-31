import 'package:cockpit/cockpit.dart';
import 'package:cockpit/src/test/cockpit_test_execution_plan.dart';
import 'package:cockpit/src/test/cockpit_test_variable_binder.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

void main() {
  const compiler = CockpitTestDocumentCompiler();

  test('binding preserves types, interpolation, and explicit JSON null', () {
    final compiled = compiler.compile(_bindingCase()).requireCase();
    final plan = CockpitTestVariableBinder().bind(
      compiled,
      inputs: const <String, Object?>{'username': 'operator'},
    );

    final action =
        (plan.steps.single.operation as CockpitTestActionPlanOperation).action;
    expect(action.value<String>(CockpitTestActionField.text), 'hello operator');
    expect(plan.caseId, 'bindingCase');
    expect(plan.secretBindings.isEmpty, isTrue);
  });

  test('missing, unknown, and ill-typed runtime inputs fail binding', () {
    final compiled = compiler
        .compile(_bindingCase(requiredInput: true))
        .requireCase();
    final binder = CockpitTestVariableBinder();

    expect(
      () => binder.bind(compiled),
      throwsA(isA<CockpitTestBindingException>()),
    );
    expect(
      () => binder.bind(compiled, inputs: const <String, Object?>{'extra': 1}),
      throwsA(isA<CockpitTestBindingException>()),
    );
    expect(
      () =>
          binder.bind(compiled, inputs: const <String, Object?>{'username': 7}),
      throwsA(isA<CockpitTestBindingException>()),
    );
  });

  test('secret plans contain only opaque dispatch tokens and references', () {
    final compiled = compiler.compile(_secretCase()).requireCase();
    final plan = CockpitTestVariableBinder().bind(compiled);
    final action =
        (plan.steps.single.operation as CockpitTestActionPlanOperation).action;
    final token = action.values[CockpitTestActionField.text];

    expect(token, isA<CockpitTestSecretToken>());
    expect(token.toString(), '<secret-token>');
    expect(token.toString(), isNot(contains('PASSWORD')));
    expect(plan.secretBindings.isEmpty, isFalse);
  });

  test('binding rejects secret references outside credential text fields', () {
    final result = compiler.compile('''
schemaVersion: cockpit.test/v2
kind: case
id: invalidSecret
target: {platform: android, targetKind: flutterApp, plane: semantic}
variables:
  password: {source: secret, type: string, reference: env:PASSWORD}
steps:
  - stepId: tapSecret
    action:
      type: tap
      locator: {text: {\$var: password}}
''');

    expect(result.isSuccess, isFalse);
    expect(
      result.diagnostics.map((diagnostic) => diagnostic.code),
      contains('secretUsageInvalid'),
    );
  });

  test('world steps bind a world from the step or from a workspace file', () {
    final compiled = compiler.compile(_worldCase()).requireCase();
    final fileOperation =
        compiled.testCase.setup.single.operation
            as CockpitTestWorldOperationTemplate;
    expect(fileOperation.file?.value, 'cockpit/worlds/relay-degraded.yaml');

    final plan = CockpitTestVariableBinder(
      worldFileReader: (_) =>
          'schemaVersion: cockpit.world/v1\n'
          'world: relay-degraded\n'
          'http:\n'
          '  - {id: health, path: /sync/health, status: 503}\n',
    ).bind(compiled);

    final setup = plan.setup.single.operation as CockpitTestWorldPlanOperation;
    expect(
      setup.world,
      CockpitWorld(
        world: 'relay-degraded',
        http: <CockpitWorldHttpRule>[
          CockpitWorldHttpRule(id: 'health', path: '/sync/health', status: 503),
        ],
      ),
    );
    expect(setup.sourceFile, 'cockpit/worlds/relay-degraded.yaml');
    final inline = plan.steps[0].operation as CockpitTestWorldPlanOperation;
    expect(
      inline.world,
      CockpitWorld(
        world: 'slow-cart',
        http: <CockpitWorldHttpRule>[
          CockpitWorldHttpRule(id: 'cart', path: '/api/cart*', delayMs: 300),
        ],
      ),
    );
    expect(plan.steps[1].operation, isA<CockpitTestClearWorldPlanOperation>());
  });

  test('a world file a world step cannot use fails binding', () {
    final compiled = compiler.compile(_worldCase()).requireCase();
    const file = 'cockpit/worlds/relay-degraded.yaml';

    CockpitTestError bind(CockpitTestWorldFileReader? reader) {
      try {
        CockpitTestVariableBinder(worldFileReader: reader).bind(compiled);
      } on CockpitTestBindingException catch (error) {
        return error.error;
      }
      throw StateError('Binding was expected to fail.');
    }

    final errors = <String, CockpitTestError>{
      'unreadable': bind(
        (_) => throw const CockpitTestWorldFileException(
          'World file is not readable.',
        ),
      ),
      'not an object': bind((_) => '[1, 2]'),
      'invalid rule': bind(
        (_) =>
            'schemaVersion: cockpit.world/v1\n'
            'world: relay\n'
            'http:\n'
            '  - {id: health, path: /sync/health, status: 700}\n',
      ),
      'no reader': bind(null),
    };
    for (final error in errors.values) {
      expect(error.code, CockpitTestErrorCode.bindingFailed);
    }
    expect(errors['unreadable']?.message, 'World file is not readable.');
    expect(
      errors['not an object']?.message,
      'World file $file is invalid: A world document must be an object at $file.',
    );
    expect(
      errors['invalid rule']?.message,
      contains('Expected a bounded integer at $file.http[0].status.'),
    );
    expect(
      errors['no reader']?.message,
      contains('no world file reader is configured'),
    );

    final inline = compiler
        .compile(
          _worldCase().replaceFirst(
            'world: {file: cockpit/worlds/relay-degraded.yaml}',
            'world: {world: relay-degraded}',
          ),
        )
        .requireCase();
    expect(
      CockpitTestVariableBinder().bind(inline).setup.single.operation,
      isA<CockpitTestWorldPlanOperation>(),
    );
  });

  test(
    'routes role locators by plane unless native-only constraints apply',
    () {
      final semanticCompiled = compiler.compile('''
schemaVersion: cockpit.test/v2
kind: case
id: roleRoutingSemantic
target: {platform: flutter, targetKind: flutterApp, plane: semantic}
steps:
  - stepId: semanticRole
    action:
      type: tap
      locator: {role: button, text: Save}
  - stepId: stepOverrideNative
    plane: native
    action:
      type: tap
      locator: {role: button, text: Save}
  - stepId: nativeIdForcesNative
    action:
      type: tap
      locator: {nativeId: foo}
  - stepId: nativeStateForcesNative
    action:
      type: tap
      locator: {role: button, enabled: true}
''').requireCase();
      final semanticPlan = CockpitTestVariableBinder().bind(semanticCompiled);
      expect(
        cockpitRequestedPlane(semanticPlan.steps[0], semanticPlan.target.plane),
        CockpitTestPlane.semantic,
      );
      expect(
        cockpitRequestedPlane(semanticPlan.steps[1], semanticPlan.target.plane),
        CockpitTestPlane.native,
      );
      expect(
        cockpitRequestedPlane(semanticPlan.steps[2], semanticPlan.target.plane),
        CockpitTestPlane.native,
      );
      expect(
        cockpitRequestedPlane(semanticPlan.steps[3], semanticPlan.target.plane),
        CockpitTestPlane.native,
      );

      final nativeCompiled = compiler.compile('''
schemaVersion: cockpit.test/v2
kind: case
id: roleRoutingNative
target: {platform: macos, targetKind: desktopApp, plane: native}
steps:
  - stepId: nativeCaseRole
    action:
      type: tap
      locator: {role: button, text: Save}
''').requireCase();
      final nativePlan = CockpitTestVariableBinder().bind(nativeCompiled);
      expect(
        cockpitRequestedPlane(nativePlan.steps[0], nativePlan.target.plane),
        CockpitTestPlane.native,
      );
    },
  );
}

String _worldCase() => '''
schemaVersion: cockpit.test/v2
kind: case
id: worldCase
target: {platform: android, targetKind: flutterApp, plane: semantic}
setup:
  - stepId: degradeRelay
    world: {file: cockpit/worlds/relay-degraded.yaml}
steps:
  - stepId: slowCart
    world:
      world: slow-cart
      http: [{id: cart, path: /api/cart*, delayMs: 300}]
  - {stepId: backToRealNetwork, clearWorld: {}}
''';

String _bindingCase({bool requiredInput = false}) =>
    '''
schemaVersion: cockpit.test/v2
kind: case
id: bindingCase
target: {platform: android, targetKind: flutterApp, plane: semantic}
variables:
  username:
    source: input
    type: string
    required: $requiredInput
    ${requiredInput ? '' : 'default: guest'}
  nullablePayload: {source: input, type: json, required: false, default: null}
steps:
  - stepId: greet
    action:
      type: enterText
      text: {\$template: "hello \${username}"}
''';

String _secretCase() => '''
schemaVersion: cockpit.test/v2
kind: case
id: secretCase
target: {platform: android, targetKind: flutterApp, plane: semantic}
variables:
  password: {source: secret, type: string, reference: env:PASSWORD}
steps:
  - stepId: enterPassword
    action:
      type: enterText
      text: {\$var: password}
''';
