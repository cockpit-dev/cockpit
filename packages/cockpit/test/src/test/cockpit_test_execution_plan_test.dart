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

  test('mock steps bind a scenario from the step or from a workspace file', () {
    final compiled = compiler.compile(_mockCase()).requireCase();
    final fileOperation =
        compiled.testCase.setup.single.operation
            as CockpitTestMockOperationTemplate;
    expect(fileOperation.file, 'cockpit/mocks/relay-degraded.yaml');

    final plan = CockpitTestVariableBinder(
      scenarioFileReader: (_) =>
          'scenario: relay-degraded\n'
          'http:\n'
          '  - {id: health, path: /sync/health, status: 503}\n',
    ).bind(compiled);

    final setup = plan.setup.single.operation as CockpitTestMockPlanOperation;
    expect(
      setup.scenario,
      const CockpitMockScenario(
        name: 'relay-degraded',
        http: <CockpitMockHttpRule>[
          CockpitMockHttpRule(id: 'health', path: '/sync/health', status: 503),
        ],
      ),
    );
    final inline = plan.steps[0].operation as CockpitTestMockPlanOperation;
    expect(
      inline.scenario,
      const CockpitMockScenario(
        name: 'slow-cart',
        http: <CockpitMockHttpRule>[
          CockpitMockHttpRule(id: 'cart', path: '/api/cart*', delayMs: 300),
        ],
      ),
    );
    expect(plan.steps[1].operation, isA<CockpitTestClearMockPlanOperation>());
  });

  test('a scenario file a mock step cannot use fails binding', () {
    final compiled = compiler.compile(_mockCase()).requireCase();
    const file = 'cockpit/mocks/relay-degraded.yaml';

    CockpitTestError bind(CockpitTestScenarioFileReader? reader) {
      try {
        CockpitTestVariableBinder(scenarioFileReader: reader).bind(compiled);
      } on CockpitTestBindingException catch (error) {
        return error.error;
      }
      throw StateError('Binding was expected to fail.');
    }

    final errors = <String, CockpitTestError>{
      'unreadable': bind(
        (_) => throw const CockpitTestScenarioFileException(
          'Mock scenario file is not readable.',
        ),
      ),
      'not an object': bind((_) => '[1, 2]'),
      'invalid rule': bind(
        (_) =>
            'scenario: relay\n'
            'http:\n'
            '  - {id: health, path: /sync/health, status: 700}\n',
      ),
      'no reader': bind(null),
    };
    for (final error in errors.values) {
      expect(error.code, CockpitTestErrorCode.bindingFailed);
    }
    expect(
      errors['unreadable']?.message,
      'Mock scenario file is not readable.',
    );
    expect(
      errors['not an object']?.message,
      'Mock scenario file $file is invalid: A mock scenario must be an '
      'object at $file.',
    );
    expect(
      errors['invalid rule']?.message,
      'Mock scenario file $file is invalid: Expected a bounded integer at '
      '$file.http[0].status.',
    );
    expect(
      errors['no reader']?.message,
      contains('no scenario file reader is configured'),
    );

    // A step that declares its scenario needs no file at all.
    final inline = compiler
        .compile(
          _mockCase().replaceFirst(
            'mock: {file: cockpit/mocks/relay-degraded.yaml}',
            'mock: {scenario: relay-degraded}',
          ),
        )
        .requireCase();
    expect(
      CockpitTestVariableBinder().bind(inline).setup.single.operation,
      isA<CockpitTestMockPlanOperation>(),
    );
  });
}

String _mockCase() => '''
schemaVersion: cockpit.test/v2
kind: case
id: mockCase
target: {platform: android, targetKind: flutterApp, plane: semantic}
setup:
  - stepId: degradeRelay
    mock: {file: cockpit/mocks/relay-degraded.yaml}
steps:
  - stepId: slowCart
    mock:
      scenario: slow-cart
      http: [{id: cart, path: /api/cart*, delayMs: 300}]
  - {stepId: backToRealNetwork, clearMock: {}}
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
