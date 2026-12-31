import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

void main() {
  test('normalizes canonical roles and preserves exact lowercase prefixes', () {
    expect(cockpitCanonicalRole('btn'), 'button');
    expect(cockpitCanonicalRole('button'), 'button');
    expect(cockpitCanonicalRole('field'), 'input');
    expect(cockpitCanonicalRole('textField'), 'input');
    expect(cockpitCanonicalRole('check'), 'checkbox');
    expect(cockpitCanonicalRole('toggle'), 'switch');
    expect(cockpitCanonicalRole('scroll'), 'list');
    expect(cockpitCanonicalRole('label'), 'text');
    expect(cockpitCanonicalRole('  CustomCard  '), 'customcard');

    expect(cockpitSelectorRolePrefix('button'), 'btn');
    expect(cockpitSelectorRolePrefix('input'), 'input');
    expect(cockpitSelectorRolePrefix('tab'), 'tab');
    expect(cockpitSelectorRolePrefix('checkbox'), 'check');
    expect(cockpitSelectorRolePrefix('switch'), 'switch');
    expect(cockpitSelectorRolePrefix('radio'), 'radio');
    expect(cockpitSelectorRolePrefix('slider'), 'slider');
    expect(cockpitSelectorRolePrefix('dialog'), 'dialog');
    expect(cockpitSelectorRolePrefix('sheet'), 'sheet');
    expect(cockpitSelectorRolePrefix('menu'), 'menu');
    expect(cockpitSelectorRolePrefix('list'), 'list');
    expect(cockpitSelectorRolePrefix('text'), 'text');
    expect(cockpitSelectorRolePrefix('btn'), isNull);
    expect(cockpitSelectorRolePrefix('customcard'), isNull);

    expect(cockpitRoleForSelectorPrefix('btn'), 'button');
    expect(cockpitRoleForSelectorPrefix('textfield'), 'input');
    expect(cockpitRoleForSelectorPrefix('toggle'), 'switch');
    expect(cockpitRoleForSelectorPrefix('scroll'), 'list');
    expect(cockpitRoleForSelectorPrefix('label'), 'text');
    expect(cockpitRoleForSelectorPrefix('FilledButton'), isNull);
    expect(cockpitRoleForSelectorPrefix('Text'), isNull);
    expect(cockpitRoleForSelectorPrefix('Dialog'), isNull);
    expect(cockpitRoleForSelectorPrefix('ListView'), isNull);
    expect(cockpitRoleForSelectorPrefix('Button'), isNull);
  });

  test(
    'infers and matches semantic roles for Material and Cupertino widgets',
    () {
      expect(cockpitInferTargetRole(typeName: 'FilledButton'), 'button');
      expect(
        cockpitInferTargetRole(typeName: 'FloatingActionButton'),
        'button',
      );
      expect(cockpitInferTargetRole(typeName: 'ActionChip'), 'button');
      expect(
        cockpitInferTargetRole(
          typeName: 'ListTile',
          supportedCommands: const {CockpitCommandType.tap},
        ),
        'button',
      );
      expect(cockpitInferTargetRole(typeName: 'ListTile'), isNull);
      expect(cockpitInferTargetRole(typeName: 'TextField'), 'input');
      expect(
        cockpitInferTargetRole(
          typeName: 'CustomBox',
          supportedCommands: const {CockpitCommandType.enterText},
        ),
        'input',
      );
      expect(cockpitInferTargetRole(typeName: 'NavigationDestination'), 'tab');
      expect(cockpitInferTargetRole(typeName: 'CheckboxListTile'), 'checkbox');
      expect(
        cockpitInferTargetRole(
          typeName: 'Semantics',
          control: const CockpitControlState(checked: CockpitCheckState.on),
        ),
        'checkbox',
      );
      expect(cockpitInferTargetRole(typeName: 'SwitchListTile'), 'switch');
      expect(
        cockpitInferTargetRole(
          typeName: 'Switch',
          control: const CockpitControlState(checked: CockpitCheckState.off),
        ),
        'switch',
      );
      expect(cockpitInferTargetRole(typeName: 'ToggleButtons'), 'switch');
      expect(cockpitInferTargetRole(typeName: 'Radio<String>'), 'radio');
      expect(cockpitInferTargetRole(typeName: 'Slider'), 'slider');
      expect(
        cockpitInferTargetRole(
          typeName: 'CustomDial',
          supportedCommands: const {CockpitCommandType.increase},
        ),
        'slider',
      );
      expect(cockpitInferTargetRole(typeName: 'AlertDialog'), 'dialog');
      expect(cockpitInferTargetRole(typeName: 'ModalBottomSheet'), 'sheet');
      expect(
        cockpitInferTargetRole(typeName: 'PopupMenuButton<String>'),
        'menu',
      );
      expect(cockpitInferTargetRole(typeName: 'ListView'), 'list');
      expect(cockpitInferTargetRole(typeName: 'Text'), 'text');
      expect(
        cockpitInferTargetRole(
          typeName: 'Text',
          supportedCommands: const {CockpitCommandType.tap},
        ),
        'button',
      );

      expect(
        cockpitTargetMatchesRole(
          'PopupMenuButton<String>',
          expectedRole: 'button',
        ),
        isTrue,
      );
      expect(
        cockpitTargetMatchesRole(
          'PopupMenuButton<String>',
          expectedRole: 'menu',
        ),
        isTrue,
      );
      expect(
        cockpitTargetMatchesRole('MyCustomCard', expectedRole: 'mycustomcard'),
        isTrue,
      );
    },
  );

  test('CockpitLocator serializes role with backward compatibility', () {
    const locator = CockpitLocator(role: 'button', text: 'Save');
    final json = locator.toJson();
    expect(json['role'], 'button');
    expect(CockpitLocator.fromJson(json), locator);

    final legacy = CockpitLocator.fromJson(const {'text': 'Save'});
    expect(legacy.role, isNull);
    expect(legacy.toJson().containsKey('role'), isFalse);
  });

  test(
    'CockpitTargetRegistry resolves role locators and disambiguates tabs',
    () {
      final registry = CockpitTargetRegistry(routeName: '/inbox');
      registry.register(
        const CockpitTarget(
          registrationId: 'appbar-title',
          text: 'Inbox',
          typeName: 'Text',
          routeName: '/inbox',
        ),
      );
      registry.register(
        const CockpitTarget(
          registrationId: 'nav-inbox',
          text: 'Inbox',
          typeName: 'NavigationDestination',
          routeName: '/inbox',
          supportedCommands: {CockpitCommandType.tap},
        ),
      );
      registry.register(
        const CockpitTarget(
          registrationId: 'dialog-ok',
          text: 'OK',
          typeName: 'FilledButton',
          routeName: '/inbox',
          supportedCommands: {CockpitCommandType.tap},
          locatorAncestors: [CockpitSnapshotAncestor(typeName: 'AlertDialog')],
        ),
      );
      registry.register(
        const CockpitTarget(
          registrationId: 'page-ok',
          text: 'OK',
          typeName: 'TextButton',
          routeName: '/inbox',
          supportedCommands: {CockpitCommandType.tap},
        ),
      );
      registry.register(
        const CockpitTarget(
          registrationId: 'save-btn',
          text: 'Save',
          typeName: 'FilledButton',
          routeName: '/inbox',
          supportedCommands: {CockpitCommandType.tap},
        ),
      );
      registry.register(
        const CockpitTarget(
          registrationId: 'save-label',
          text: 'Save',
          typeName: 'Text',
          routeName: '/inbox',
          supportedCommands: {CockpitCommandType.tap},
        ),
      );

      final tab = registry.resolve(CockpitSelector.parse('tab["Inbox"]'));
      expect(tab.isSuccess, isTrue);
      expect(tab.target?.registrationId, 'nav-inbox');

      final dialogOk = registry.resolve(
        CockpitSelector.parse('dialog >> btn["OK"]'),
      );
      expect(dialogOk.isSuccess, isTrue);
      expect(dialogOk.target?.registrationId, 'dialog-ok');

      final save = registry.resolve(CockpitSelector.parse('btn["Save"]'));
      expect(save.isSuccess, isTrue);
      expect(save.target?.registrationId, 'save-btn');

      final title = registry.resolve(CockpitSelector.parse('text["Inbox"]'));
      expect(title.isSuccess, isTrue);
      expect(title.target?.registrationId, 'appbar-title');
    },
  );

  test(
    'text role prefers standalone passive Text over RichText and button labels while keeping genuine ambiguity',
    () {
      final registry = CockpitTargetRegistry(routeName: '/inbox')
        ..register(
          const CockpitTarget(
            registrationId: 'appbar-inbox-text',
            text: 'Inbox',
            typeName: 'Text',
            routeName: '/inbox',
            locatorAncestors: [
              CockpitSnapshotAncestor(typeName: 'AppBar'),
              CockpitSnapshotAncestor(typeName: 'Scaffold'),
            ],
          ),
        )
        ..register(
          const CockpitTarget(
            registrationId: 'appbar-inbox-richtext',
            text: 'Inbox',
            typeName: 'RichText',
            routeName: '/inbox',
            locatorAncestors: [
              CockpitSnapshotAncestor(typeName: 'Text'),
              CockpitSnapshotAncestor(typeName: 'AppBar'),
            ],
          ),
        )
        ..register(
          const CockpitTarget(
            registrationId: 'nav-inbox-label',
            text: 'Inbox',
            typeName: 'Text',
            routeName: '/inbox',
            locatorAncestors: [
              CockpitSnapshotAncestor(typeName: '_NavigationButton'),
            ],
          ),
        )
        ..register(
          const CockpitTarget(
            registrationId: 'filled-inbox-label',
            text: 'Inbox',
            typeName: 'Text',
            routeName: '/inbox',
            keyValue: 'inbox-inner-key',
            locatorAncestors: [
              CockpitSnapshotAncestor(typeName: 'FilledButton'),
            ],
          ),
        )
        ..register(
          const CockpitTarget(
            registrationId: 'dup-first',
            text: 'Duplicate',
            typeName: 'Text',
            routeName: '/inbox',
          ),
        )
        ..register(
          const CockpitTarget(
            registrationId: 'dup-second',
            text: 'Duplicate',
            typeName: 'Text',
            routeName: '/inbox',
          ),
        )
        ..register(
          const CockpitTarget(
            registrationId: 'save-btn-text',
            text: 'Save',
            typeName: 'Text',
            routeName: '/inbox',
            locatorAncestors: [
              CockpitSnapshotAncestor(typeName: 'FilledButton'),
            ],
          ),
        )
        ..register(
          const CockpitTarget(
            registrationId: 'save-btn-richtext',
            text: 'Save',
            typeName: 'RichText',
            routeName: '/inbox',
            locatorAncestors: [
              CockpitSnapshotAncestor(typeName: 'Text'),
              CockpitSnapshotAncestor(typeName: 'FilledButton'),
            ],
          ),
        );

      final inbox = registry.resolve(CockpitSelector.parse('text["Inbox"]'));
      expect(inbox.isSuccess, isTrue);
      expect(inbox.target?.registrationId, 'appbar-inbox-text');

      final duplicate = registry.resolve(
        CockpitSelector.parse('text["Duplicate"]'),
      );
      expect(duplicate.isSuccess, isFalse);
      expect(duplicate.error?.code, CockpitCommandError.ambiguousTargetCode);

      final save = registry.resolve(CockpitSelector.parse('text["Save"]'));
      expect(save.isSuccess, isTrue);
      expect(save.target?.registrationId, 'save-btn-text');
    },
  );

  test(
    'explicitRole overrides canonical heuristics while preserving custom role fallback',
    () {
      expect(
        cockpitInferTargetRole(
          typeName: 'GestureDetector',
          explicitRole: 'toggle',
          supportedCommands: const {CockpitCommandType.tap},
        ),
        'switch',
      );
      expect(
        cockpitInferTargetRole(
          typeName: 'CustomPaint',
          explicitRole: 'chartBar',
          supportedCommands: const {CockpitCommandType.tap},
        ),
        'chartBar',
      );

      // Canonical explicit role strictly blocks false heuristic match.
      expect(
        cockpitTargetMatchesRole(
          'BrandSwitch',
          explicitRole: 'switch',
          supportedCommands: const {CockpitCommandType.tap},
          expectedRole: 'switch',
        ),
        isTrue,
      );
      expect(
        cockpitTargetMatchesRole(
          'BrandSwitch',
          explicitRole: 'switch',
          supportedCommands: const {CockpitCommandType.tap},
          expectedRole: 'toggle',
        ),
        isTrue,
      );
      expect(
        cockpitTargetMatchesRole(
          'BrandSwitch',
          explicitRole: 'switch',
          supportedCommands: const {CockpitCommandType.tap},
          expectedRole: 'btn',
        ),
        isFalse,
      );
      expect(
        cockpitTargetMatchesRole(
          'PopupMenuButton<String>',
          explicitRole: 'menu',
          supportedCommands: const {CockpitCommandType.tap},
          expectedRole: 'btn',
        ),
        isTrue,
      );

      // Non-canonical explicit roles stay isolated from heuristic canonical
      // fallbacks (for example a chart bar supporting tap does not match btn).
      expect(
        cockpitTargetMatchesRole(
          'CustomPaint',
          explicitRole: 'TodoProgressChart',
          supportedCommands: const {CockpitCommandType.tap},
          expectedRole: 'todoprogresschart',
        ),
        isTrue,
      );
      expect(
        cockpitTargetMatchesRole(
          'CustomPaint',
          explicitRole: 'TodoProgressChart',
          supportedCommands: const {CockpitCommandType.tap},
          expectedRole: 'btn',
        ),
        isFalse,
      );
      expect(
        cockpitTargetMatchesRole(
          'CustomPaint',
          explicitRole: 'chartBar',
          supportedCommands: const {CockpitCommandType.tap},
          expectedRole: 'btn',
        ),
        isFalse,
      );
      expect(
        cockpitTargetMatchesRole(
          'CustomPaint',
          explicitRole: 'chartBar',
          supportedCommands: const {CockpitCommandType.tap},
          expectedRole: 'switch',
        ),
        isFalse,
      );
    },
  );

  test('infers custom design-system roles by widget class suffix', () {
    expect(
      cockpitInferTargetRole(
        typeName: 'BrandSwitch',
        supportedCommands: const {CockpitCommandType.tap},
      ),
      'switch',
    );
    expect(
      cockpitInferTargetRole(
        typeName: 'CompactToggle',
        control: const CockpitControlState(selected: false),
      ),
      'switch',
    );
    expect(cockpitInferTargetRole(typeName: 'BrandSwitch'), isNull);
    expect(cockpitInferTargetRole(typeName: 'CompactToggle'), isNull);
    expect(cockpitInferTargetRole(typeName: 'SwitchTheme'), isNull);
    expect(cockpitInferTargetRole(typeName: 'BrandCheckbox'), 'checkbox');
    expect(cockpitInferTargetRole(typeName: 'BrandRadio'), 'radio');
    expect(cockpitInferTargetRole(typeName: 'BrandSlider'), 'slider');
    expect(cockpitInferTargetRole(typeName: 'ImageSlider'), isNull);
    expect(cockpitInferTargetRole(typeName: 'CarouselSlider'), isNull);
    expect(cockpitInferTargetRole(typeName: 'BannerSlider'), isNull);
    expect(cockpitInferTargetRole(typeName: 'SliderTheme'), isNull);
    expect(cockpitInferTargetRole(typeName: 'AppTextField'), 'input');
    expect(cockpitInferTargetRole(typeName: 'BrandTextInput'), 'input');
    expect(cockpitInferTargetRole(typeName: 'HeaderSearchField'), 'input');
    expect(
      cockpitInferTargetRole(
        typeName: 'NavTab',
        supportedCommands: const {CockpitCommandType.tap},
      ),
      'tab',
    );
    expect(
      cockpitInferTargetRole(
        typeName: 'BrandTabItem',
        supportedCommands: const {CockpitCommandType.tap},
      ),
      'tab',
    );
    expect(cockpitInferTargetRole(typeName: 'SettingsTab'), isNull);
    expect(cockpitInferTargetRole(typeName: 'TabBar'), isNull);
    expect(cockpitInferTargetRole(typeName: 'TabBarView'), isNull);
    expect(cockpitInferTargetRole(typeName: 'TabController'), isNull);
    expect(cockpitInferTargetRole(typeName: 'TradeConfirmModal'), 'dialog');
    expect(cockpitInferTargetRole(typeName: 'BrandDialog'), 'dialog');
    expect(cockpitInferTargetRole(typeName: 'ModalBarrier'), isNull);
    expect(cockpitInferTargetRole(typeName: 'ModalRoute'), isNull);
    expect(cockpitInferTargetRole(typeName: 'ModalScope'), isNull);
    expect(cockpitInferTargetRole(typeName: 'AssetPickerSheet'), 'sheet');
    expect(cockpitInferTargetRole(typeName: 'Spreadsheet'), isNull);
    expect(cockpitInferTargetRole(typeName: 'StyleSheet'), isNull);
    expect(cockpitInferTargetRole(typeName: 'Worksheet'), isNull);
    expect(cockpitInferTargetRole(typeName: 'DataSheet'), isNull);
    expect(cockpitInferTargetRole(typeName: 'BalanceSheet'), isNull);
    expect(cockpitInferTargetRole(typeName: 'ButtonBar'), isNull);
    expect(cockpitInferTargetRole(typeName: 'TextButtonTheme'), isNull);
    expect(cockpitInferTargetRole(typeName: 'SegmentedButton'), isNull);
    expect(
      cockpitInferTargetRole(typeName: 'DropdownButtonHideUnderline'),
      isNull,
    );
    expect(cockpitInferTargetRole(typeName: 'GestureDetector'), isNull);
    expect(cockpitInferTargetRole(typeName: 'InkWell'), isNull);
    expect(
      cockpitInferTargetRole(
        typeName: 'InkWell',
        supportedCommands: const {CockpitCommandType.tap},
      ),
      'button',
    );
  });

  test(
    'registry resolves explicit role priority, ancestor role, and preserves nearest candidate role fallback',
    () {
      final registry = CockpitTargetRegistry(routeName: '/custom')
        ..register(
          const CockpitTarget(
            registrationId: 'generic-switch',
            text: 'Dark mode',
            typeName: 'GestureDetector',
            routeName: '/custom',
            supportedCommands: {CockpitCommandType.tap},
          ),
        )
        ..register(
          const CockpitTarget(
            registrationId: 'explicit-switch',
            text: 'Dark mode',
            typeName: 'BrandSwitch',
            role: 'switch',
            routeName: '/custom',
            supportedCommands: {CockpitCommandType.tap},
          ),
        )
        ..register(
          const CockpitTarget(
            registrationId: 'fallback-switch',
            text: 'Dark mode',
            typeName: 'BrandSwitch',
            routeName: '/custom',
            supportedCommands: {CockpitCommandType.tap},
          ),
        )
        ..register(
          const CockpitTarget(
            registrationId: 'modal-ok',
            text: 'OK',
            typeName: 'FilledButton',
            routeName: '/custom',
            supportedCommands: {CockpitCommandType.tap},
            locatorAncestors: [
              CockpitSnapshotAncestor(
                typeName: 'CockpitTargetMeta',
                role: 'dialog',
                textPreview: 'Confirm trade',
              ),
            ],
          ),
        );

      final matchedSwitch = registry.resolve(
        CockpitSelector.parse('switch["Dark mode"]'),
      );
      expect(matchedSwitch.isSuccess, isTrue);
      expect(matchedSwitch.target?.registrationId, 'explicit-switch');

      final modalOk = registry.resolve(
        CockpitSelector.parse('dialog >> btn["OK"]'),
      );
      expect(modalOk.isSuccess, isTrue);
      expect(modalOk.target?.registrationId, 'modal-ok');
      expect(
        cockpitAncestorMatchesRole(
          'CockpitTargetMeta',
          explicitRole: 'dialog',
          expectedRole: 'dialog',
        ),
        isTrue,
      );

      final miss = registry.resolve(
        CockpitSelector.parse('switch["Dark mod"]'),
      );
      expect(miss.isSuccess, isFalse);
      final nearest =
          (miss.error!.details['nearestCandidates']! as List<Object?>)
              .cast<Map<String, Object?>>();
      expect(nearest.any((entry) => entry['role'] == 'switch'), isTrue);
    },
  );

  test(
    'tab ancestor boundary stops inherited tab role and container bars do not grant tab role',
    () {
      final registry = CockpitTargetRegistry(routeName: '/tabs')
        ..register(
          const CockpitTarget(
            registrationId: 'inside-tabbarview',
            text: 'Profile',
            typeName: 'GestureDetector',
            routeName: '/tabs',
            supportedCommands: {CockpitCommandType.tap},
            locatorAncestors: [
              CockpitSnapshotAncestor(typeName: 'TabBarView'),
              CockpitSnapshotAncestor(typeName: 'Tab', role: 'tab'),
            ],
          ),
        )
        ..register(
          const CockpitTarget(
            registrationId: 'inside-navbar',
            text: 'Help',
            typeName: 'GestureDetector',
            routeName: '/tabs',
            supportedCommands: {CockpitCommandType.tap},
            locatorAncestors: [
              CockpitSnapshotAncestor(typeName: 'NavigationBar'),
            ],
          ),
        )
        ..register(
          const CockpitTarget(
            registrationId: 'inside-destination',
            text: 'Home',
            typeName: 'GestureDetector',
            routeName: '/tabs',
            supportedCommands: {CockpitCommandType.tap},
            locatorAncestors: [
              CockpitSnapshotAncestor(typeName: 'NavigationDestination'),
            ],
          ),
        );

      expect(
        registry.resolve(CockpitSelector.parse('tab["Profile"]')).isSuccess,
        isFalse,
      );
      expect(
        registry.resolve(CockpitSelector.parse('tab["Help"]')).isSuccess,
        isFalse,
      );
      final home = registry.resolve(CockpitSelector.parse('tab["Home"]'));
      expect(home.isSuccess, isTrue);
      expect(home.target?.registrationId, 'inside-destination');
    },
  );
}
