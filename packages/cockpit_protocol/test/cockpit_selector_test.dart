import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

void main() {
  test('parses compact multi-condition selectors', () {
    expect(
      CockpitSelector.parse(
        'Dialog >> TextButton#save@save-key["Save"]'
        '[tip="Save changes"][route="/edit"][path="/dialog/save"]:nth(2)',
      ),
      const CockpitLocator(
        cockpitId: 'save',
        key: 'save-key',
        text: 'Save',
        tooltip: 'Save changes',
        type: 'TextButton',
        route: '/edit',
        path: '/dialog/save',
        index: 1,
        ancestor: CockpitLocator(type: 'Dialog'),
      ),
    );
  });

  test('plain targets stay exact and text modes are explicit', () {
    expect(CockpitSelector.parse('Save'), const CockpitLocator(text: 'Save'));
    expect(
      CockpitSelector.parse('[*="Save"]'),
      const CockpitLocator(
        text: 'Save',
        matchMode: CockpitTextMatchMode.contains,
      ),
    );
    expect(
      CockpitSelector.parse('[tip~="Svae"]'),
      const CockpitLocator(
        tooltip: 'Svae',
        matchMode: CockpitTextMatchMode.fuzzy,
      ),
    );
    expect(
      CockpitSelector.parse('[sem*="Dashboard"]'),
      const CockpitLocator(
        semanticId: 'Dashboard',
        matchMode: CockpitTextMatchMode.contains,
      ),
    );
  });

  test(
    'distinguishes explicit selectors from free-text inspection queries',
    () {
      expect(CockpitSelector.isExplicit('Save changes'), isFalse);
      expect(CockpitSelector.isExplicit('Release notes [draft]'), isFalse);
      expect(CockpitSelector.isExplicit('@save-key'), isTrue);
      expect(CockpitSelector.isExplicit('#save'), isTrue);
      expect(CockpitSelector.isExplicit('FilledButton["Save"]'), isTrue);
      expect(CockpitSelector.isExplicit('Dialog >> Continue'), isTrue);
    },
  );

  test('formats canonical selectors which round trip', () {
    const locator = CockpitLocator(
      cockpitId: 'save',
      text: 'Save "now"',
      type: 'FilledButton',
      route: '/edit',
      ancestor: CockpitLocator(
        type: 'Dialog',
        ancestor: CockpitLocator(key: 'root-dialog'),
      ),
    );

    final selector = CockpitSelector.format(locator);

    expect(
      selector,
      '@root-dialog >> Dialog >> FilledButton#save["Save \\"now\\""]'
      '[route="/edit"]',
    );
    expect(CockpitSelector.parse(selector), locator);
  });

  test('parses and formats layered structural scopes without losing order', () {
    const locator = CockpitLocator(
      type: 'TextButton',
      text: 'Buy',
      index: 1,
      ancestor: CockpitLocator(
        type: 'Positioned',
        ancestor: CockpitLocator(type: 'Stack'),
      ),
    );

    const selector = 'Stack >> Positioned >> TextButton["Buy"]:nth(2)';
    expect(CockpitSelector.parse(selector), locator);
    expect(CockpitSelector.format(locator), selector);
    expect(CockpitSelector.isExplicit(selector), isTrue);
  });

  test('preserves stable index on a plain text locator', () {
    const locator = CockpitLocator(text: 'Continue', index: 1);

    expect(CockpitSelector.format(locator), '["Continue"]:nth(2)');
    expect(CockpitSelector.parse(CockpitSelector.format(locator)), locator);
  });

  test('formats semantic match modes without losing their meaning', () {
    const locator = CockpitLocator(
      semanticId: 'Dashboard',
      matchMode: CockpitTextMatchMode.fuzzy,
    );

    expect(CockpitSelector.format(locator), '[sem~="Dashboard"]');
    expect(CockpitSelector.parse(CockpitSelector.format(locator)), locator);
  });

  test('formats live target refs as compact standalone selectors', () {
    const locator = CockpitLocator(ref: 'a7b9x2');

    expect(CockpitSelector.isExplicit(':a7b9x2'), isTrue);
    expect(CockpitSelector.parse(':A7B9X2'), locator);
    expect(CockpitSelector.format(locator), ':a7b9x2');
    expect(
      () => CockpitSelector.parse('Dialog >> :a7b9x2'),
      throwsFormatException,
    );
    expect(() => CockpitSelector.parse(':a7'), throwsFormatException);
  });

  test('rejects ambiguous or malformed selectors', () {
    expect(
      () => CockpitSelector.parse('[*="Save"][tip~="Svae"]'),
      throwsFormatException,
    );
    expect(() => CockpitSelector.parse(':nth(0)'), throwsFormatException);
    expect(() => CockpitSelector.parse('Dialog >> '), throwsFormatException);
    expect(() => CockpitSelector.parse('[unknown="x"]'), throwsFormatException);
    expect(
      () => CockpitSelector.parse('[reg="internal"]'),
      throwsFormatException,
    );
    expect(() => CockpitSelector.parse('[/="Save.*"]'), throwsFormatException);
    expect(
      () => CockpitSelector.format(
        const CockpitLocator(registrationId: 'internal'),
      ),
      throwsFormatException,
    );
    expect(
      () => CockpitSelector.format(
        const CockpitLocator(
          text: 'Save.*',
          matchMode: CockpitTextMatchMode.regex,
        ),
      ),
      throwsFormatException,
    );
    expect(() => CockpitSelector.parse('""'), throwsFormatException);
    expect(() => CockpitSelector.parse('*""'), throwsFormatException);
    expect(() => CockpitSelector.parse('~""'), throwsFormatException);
    expect(() => CockpitSelector.parse('btn*""'), throwsFormatException);
    expect(
      () => CockpitSelector.parse('btn*"Save"[tip~="Other"]'),
      throwsFormatException,
    );
    expect(
      () => CockpitSelector.parse('btn*"Save"["Other"]'),
      throwsFormatException,
    );
    expect(
      () => CockpitSelector.parse('btn[role="tab"]'),
      throwsFormatException,
    );
    expect(() => CockpitSelector.parse('[role*="btn"]'), throwsFormatException);
    expect(() => CockpitSelector.parse('[role=""]'), throwsFormatException);
    expect(() => CockpitSelector.parse('btn:foo'), throwsFormatException);
    expect(() => CockpitSelector.parse('*"unclosed'), throwsFormatException);
  });

  test('parses and formats semantic role selectors and aliases', () {
    expect(
      CockpitSelector.parse('[role="button"]'),
      const CockpitLocator(role: 'button'),
    );
    expect(
      CockpitSelector.parse('[role="textField"]'),
      const CockpitLocator(role: 'input'),
    );
    expect(
      CockpitSelector.parse('btn["Save"]'),
      const CockpitLocator(role: 'button', text: 'Save'),
    );
    expect(
      CockpitSelector.parse('input["Search"]'),
      const CockpitLocator(role: 'input', text: 'Search'),
    );
    expect(
      CockpitSelector.parse('field["Email"]'),
      const CockpitLocator(role: 'input', text: 'Email'),
    );
    expect(
      CockpitSelector.parse('textfield["Password"]'),
      const CockpitLocator(role: 'input', text: 'Password'),
    );
    expect(
      CockpitSelector.parse('tab["Inbox"]'),
      const CockpitLocator(role: 'tab', text: 'Inbox'),
    );
    expect(
      CockpitSelector.parse('check["High"]'),
      const CockpitLocator(role: 'checkbox', text: 'High'),
    );
    expect(
      CockpitSelector.parse('switch["Compact"]'),
      const CockpitLocator(role: 'switch', text: 'Compact'),
    );
    expect(
      CockpitSelector.parse('toggle["Dark mode"]'),
      const CockpitLocator(role: 'switch', text: 'Dark mode'),
    );
    expect(
      CockpitSelector.parse('btn:nth(2)'),
      const CockpitLocator(role: 'button', index: 1),
    );
    expect(
      CockpitSelector.parse('btn#save'),
      const CockpitLocator(role: 'button', cockpitId: 'save'),
    );
    expect(
      CockpitSelector.parse('btn@save-key'),
      const CockpitLocator(role: 'button', key: 'save-key'),
    );
    expect(
      CockpitSelector.parse('btn*"Save"'),
      const CockpitLocator(
        role: 'button',
        text: 'Save',
        matchMode: CockpitTextMatchMode.contains,
      ),
    );
    expect(
      CockpitSelector.parse('btn~"Save"'),
      const CockpitLocator(
        role: 'button',
        text: 'Save',
        matchMode: CockpitTextMatchMode.fuzzy,
      ),
    );
    expect(
      CockpitSelector.parse('dialog >> btn["OK"]'),
      const CockpitLocator(
        role: 'button',
        text: 'OK',
        ancestor: CockpitLocator(role: 'dialog'),
      ),
    );
    expect(
      CockpitSelector.parse('Dialog >> btn["OK"]'),
      const CockpitLocator(
        role: 'button',
        text: 'OK',
        ancestor: CockpitLocator(type: 'Dialog'),
      ),
    );
    expect(
      CockpitSelector.parse('Button["Save"]'),
      const CockpitLocator(type: 'Button', text: 'Save'),
    );
    expect(
      CockpitSelector.parse('Text["Save"]'),
      const CockpitLocator(type: 'Text', text: 'Save'),
    );
    expect(
      CockpitSelector.parse('text["Save"]'),
      const CockpitLocator(role: 'text', text: 'Save'),
    );

    const roundTripCases = <(CockpitLocator, String)>[
      (CockpitLocator(role: 'button'), '[role="button"]'),
      (CockpitLocator(role: 'button', text: 'Save'), 'btn["Save"]'),
      (CockpitLocator(role: 'input', text: 'Search'), 'input["Search"]'),
      (CockpitLocator(role: 'tab', text: 'Inbox'), 'tab["Inbox"]'),
      (CockpitLocator(role: 'checkbox', text: 'High'), 'check["High"]'),
      (CockpitLocator(role: 'switch', text: 'Compact'), 'switch["Compact"]'),
      (CockpitLocator(role: 'button', index: 1), 'btn:nth(2)'),
      (CockpitLocator(role: 'button', cockpitId: 'save'), 'btn#save'),
      (CockpitLocator(role: 'button', key: 'save-key'), 'btn@save-key'),
      (
        CockpitLocator(
          role: 'button',
          text: 'Save',
          matchMode: CockpitTextMatchMode.contains,
        ),
        'btn[*="Save"]',
      ),
      (
        CockpitLocator(
          role: 'button',
          text: 'OK',
          ancestor: CockpitLocator(role: 'dialog'),
        ),
        'dialog >> btn["OK"]',
      ),
      (
        CockpitLocator(role: 'custom-card', text: 'Hi'),
        '["Hi"][role="custom-card"]',
      ),
      (
        CockpitLocator(type: 'FilledButton', role: 'button', text: 'Save'),
        'FilledButton["Save"][role="button"]',
      ),
    ];
    for (final (locator, expected) in roundTripCases) {
      expect(CockpitSelector.format(locator), expected);
      expect(CockpitSelector.parse(expected), locator);
    }
  });

  test('parses quoted text segments and short contains/fuzzy prefixes', () {
    expect(
      CockpitSelector.parse('"Verify Drift world seed"'),
      const CockpitLocator(text: 'Verify Drift world seed'),
    );
    expect(
      CockpitSelector.parse('"Verify Drift world seed" >> "Open"'),
      const CockpitLocator(
        text: 'Open',
        ancestor: CockpitLocator(text: 'Verify Drift world seed'),
      ),
    );
    expect(
      CockpitSelector.parse('"Verify Drift world seed" >> btn["Open"]'),
      const CockpitLocator(
        role: 'button',
        text: 'Open',
        ancestor: CockpitLocator(text: 'Verify Drift world seed'),
      ),
    );
    expect(
      CockpitSelector.parse('"Open":nth(2)'),
      const CockpitLocator(text: 'Open', index: 1),
    );
    expect(
      CockpitSelector.parse('*"Queue brief"'),
      const CockpitLocator(
        text: 'Queue brief',
        matchMode: CockpitTextMatchMode.contains,
      ),
    );
    expect(
      CockpitSelector.parse('~"Save changes"'),
      const CockpitLocator(
        text: 'Save changes',
        matchMode: CockpitTextMatchMode.fuzzy,
      ),
    );
    expect(
      CockpitSelector.parse('*"Queue brief" >> "Open":nth(2)'),
      const CockpitLocator(
        text: 'Open',
        index: 1,
        ancestor: CockpitLocator(
          text: 'Queue brief',
          matchMode: CockpitTextMatchMode.contains,
        ),
      ),
    );

    expect(CockpitSelector.isExplicit('button'), isFalse);
    expect(CockpitSelector.isExplicit('dialog'), isFalse);
    expect(CockpitSelector.isExplicit('"Verify Drift world seed"'), isTrue);
    expect(CockpitSelector.isExplicit('*"Queue brief"'), isTrue);
    expect(CockpitSelector.isExplicit('~"Save changes"'), isTrue);
    expect(CockpitSelector.isExplicit('btn["Save"]'), isTrue);
    expect(CockpitSelector.isExplicit('btn*"Save"'), isTrue);
    expect(CockpitSelector.isExplicit('btn~"Save"'), isTrue);
    expect(CockpitSelector.isExplicit('btn#save'), isTrue);
    expect(CockpitSelector.isExplicit('btn@save-key'), isTrue);
    expect(CockpitSelector.isExplicit('btn:nth(2)'), isTrue);
    expect(CockpitSelector.isExplicit('[role="button"]'), isTrue);
    expect(CockpitSelector.isExplicit('dialog >> btn["OK"]'), isTrue);
  });

  test('escapes backslashes and quotes in registry selector hints', () {
    const label = r'Path C:\dir "quoted"';
    final registry = CockpitTargetRegistry(routeName: '/files')
      ..register(
        const CockpitTarget(
          registrationId: 'file-label',
          routeName: '/files',
          typeName: 'Text',
          text: label,
        ),
      );

    final result = registry.resolve(
      const CockpitLocator(type: 'ElevatedButton', text: label),
    );
    expect(result.isSuccess, isFalse);
    final hints = result.error!.details['selectorHints']! as List<Object?>;
    final selector =
        (hints.first! as Map<String, Object?>)['selector']! as String;
    expect(selector, r'Text["Path C:\\dir \"quoted\""]');
    expect(CockpitSelector.parse(selector).text, label);
  });

  test('round trips plain text containing quotes or shorthand prefixes', () {
    const cases = <String>[
      '"Leading quote',
      '"Quoted"',
      '*"Contains"',
      '~"Fuzzy"',
      'prefix*"middle"',
      'prefix~"middle"',
      'unbalanced "quote',
    ];
    for (final text in cases) {
      final locator = CockpitLocator(text: text);
      final formatted = CockpitSelector.format(locator);
      expect(formatted, startsWith('["'), reason: 'should quote $text');
      expect(CockpitSelector.parse(formatted), locator);
    }
  });
}
