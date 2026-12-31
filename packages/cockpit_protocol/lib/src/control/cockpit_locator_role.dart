import '../runtime/cockpit_control_state.dart';
import 'cockpit_command_type.dart';

const Map<String, String> _roleAliases = <String, String>{
  'btn': 'button',
  'button': 'button',
  'input': 'input',
  'field': 'input',
  'textfield': 'input',
  'tab': 'tab',
  'check': 'checkbox',
  'checkbox': 'checkbox',
  'switch': 'switch',
  'toggle': 'switch',
  'radio': 'radio',
  'slider': 'slider',
  'dialog': 'dialog',
  'sheet': 'sheet',
  'menu': 'menu',
  'list': 'list',
  'scroll': 'list',
  'text': 'text',
  'label': 'text',
};

const Map<String, String> _canonicalRolePrefixes = <String, String>{
  'button': 'btn',
  'input': 'input',
  'tab': 'tab',
  'checkbox': 'check',
  'switch': 'switch',
  'radio': 'radio',
  'slider': 'slider',
  'dialog': 'dialog',
  'sheet': 'sheet',
  'menu': 'menu',
  'list': 'list',
  'text': 'text',
};

const Set<String> _inputTypes = <String>{
  'textfield',
  'textformfield',
  'cupertinotextfield',
  'cupertinosearchtextfield',
  'editabletext',
  'searchbar',
};

const Set<String> _tabTypes = <String>{
  'tab',
  'navigationdestination',
  'navigationraildestination',
  'navigationdrawerdestination',
  'bottomnavigationbaritem',
  'cupertinotabbar',
};

const Set<String> _checkboxTypes = <String>{
  'checkbox',
  'checkboxlisttile',
  'cupertinocheckbox',
};

const Set<String> _switchTypes = <String>{
  'switch',
  'switchlisttile',
  'cupertinoswitch',
  'adaptiveswitch',
  'togglebuttons',
};

const Set<String> _radioTypes = <String>{
  'radio',
  'radiolisttile',
  'cupertinoradio',
};

const Set<String> _sliderTypes = <String>{
  'slider',
  'cupertinoslider',
  'rangeslider',
};

const Set<String> _dialogTypes = <String>{
  'dialog',
  'alertdialog',
  'simpledialog',
  'cupertinoalertdialog',
  'aboutdialog',
};

const Set<String> _sheetTypes = <String>{
  'bottomsheet',
  'modalbottomsheet',
  'draggablescrollablesheet',
  'cupertinoactionsheet',
};

const Set<String> _menuTypes = <String>{
  'popupmenubutton',
  'popupmenuitem',
  'dropdownmenu',
  'dropdownmenuitem',
  'dropdownbutton',
  'dropdownbuttonformfield',
  'menuanchor',
  'menuitembutton',
  'submenubutton',
};

const Set<String> _listTypes = <String>{
  'listview',
  'gridview',
  'customscrollview',
  'singlechildscrollview',
  'pageview',
  'reorderablelistview',
  'scrollable',
  'nestedscrollview',
};

const Set<String> _buttonTypes = <String>{
  'floatingactionbutton',
  'cupertinobutton',
  'actionchip',
  'chip',
  'filterchip',
  'choicechip',
  'inputchip',
  'iconbutton',
  'popupmenubutton',
};

const Set<String> _gestureButtonPrimitiveTypes = <String>{
  'gesturedetector',
  'inkwell',
  'inkresponse',
};

const Set<String> _excludedButtonSuffixes = <String>{
  'theme',
  'bar',
  'listener',
  'hideunderline',
  'group',
  'row',
  'label',
  'icon',
  'badge',
};

const Set<String> _excludedButtonTypes = <String>{'segmentedbutton'};

const Set<String> _excludedSheetTypes = <String>{
  'spreadsheet',
  'stylesheet',
  'worksheet',
  'datasheet',
  'balancesheet',
};

const Set<String> _excludedSliderTypes = <String>{
  'imageslider',
  'carouselslider',
  'bannerslider',
};

const Set<String> _textTypes = <String>{
  'text',
  'richtext',
  'selectabletext',
  'autosizetext',
};

/// Normalizes [raw] to its canonical semantic role name, or returns the
/// trimmed lowercase custom role when it does not match a built-in role.
String cockpitCanonicalRole(String raw) {
  final normalized = raw.trim().toLowerCase();
  return _roleAliases[normalized] ?? normalized;
}

/// Returns the shortest selector prefix for a canonical role, or `null` for
/// custom non-canonical roles (which format as `[role="..."]`).
String? cockpitSelectorRolePrefix(String canonicalRole) =>
    _canonicalRolePrefixes[canonicalRole];

/// Resolves an exact lowercase selector prefix/alias to its canonical role.
///
/// PascalCase widget names (for example `FilledButton`, `Text`, `Dialog`,
/// `ListView`) always return `null` so role syntax never collides with type
/// selectors.
String? cockpitRoleForSelectorPrefix(String prefix) => _roleAliases[prefix];

/// Classifies a target into one of the 12 canonical semantic roles, returns
/// [explicitRole] when non-canonical, or `null` if no role applies.
String? cockpitInferTargetRole({
  String? typeName,
  String? explicitRole,
  Set<CockpitCommandType> supportedCommands = const <CockpitCommandType>{},
  CockpitControlState? control,
}) {
  final trimmedExplicit = explicitRole?.trim();
  if (trimmedExplicit != null && trimmedExplicit.isNotEmpty) {
    final canonical = cockpitCanonicalRole(trimmedExplicit);
    return _canonicalRolePrefixes.containsKey(canonical)
        ? canonical
        : trimmedExplicit;
  }

  final baseType = _baseTypeName(typeName);
  if (_inputTypes.contains(baseType) ||
      baseType.endsWith('textfield') ||
      baseType.endsWith('textinput') ||
      baseType.endsWith('searchfield') ||
      supportedCommands.contains(CockpitCommandType.enterText) ||
      supportedCommands.contains(CockpitCommandType.setTextEditingValue)) {
    return 'input';
  }
  if (_switchTypes.contains(baseType) ||
      ((baseType.endsWith('switch') || baseType.endsWith('toggle')) &&
          !baseType.endsWith('theme') &&
          (supportedCommands.isNotEmpty || control != null))) {
    return 'switch';
  }
  if (_radioTypes.contains(baseType) || baseType.endsWith('radio')) {
    return 'radio';
  }
  if (_checkboxTypes.contains(baseType) ||
      baseType.endsWith('checkbox') ||
      control?.checked != null) {
    return 'checkbox';
  }
  if (_sliderTypes.contains(baseType) ||
      (baseType.endsWith('slider') &&
          !_excludedSliderTypes.contains(baseType) &&
          !baseType.endsWith('theme')) ||
      supportedCommands.contains(CockpitCommandType.increase) ||
      supportedCommands.contains(CockpitCommandType.decrease)) {
    return 'slider';
  }
  if (_tabTypes.contains(baseType) ||
      ((baseType.endsWith('tab') || baseType.endsWith('tabitem')) &&
          !_excludedTabTypes.contains(baseType) &&
          supportedCommands.contains(CockpitCommandType.tap))) {
    return 'tab';
  }
  if (_dialogTypes.contains(baseType) ||
      ((baseType.endsWith('dialog') || baseType.endsWith('modal')) &&
          !_excludedModalTypes.contains(baseType))) {
    return 'dialog';
  }
  if (_sheetTypes.contains(baseType) ||
      (baseType.endsWith('sheet') && !_excludedSheetTypes.contains(baseType))) {
    return 'sheet';
  }
  if (_menuTypes.contains(baseType)) return 'menu';
  if (_listTypes.contains(baseType)) return 'list';
  if (_isButtonType(baseType, supportedCommands) ||
      supportedCommands.contains(CockpitCommandType.tap)) {
    return 'button';
  }
  if (_textTypes.contains(baseType)) return 'text';
  return null;
}

/// Returns whether a target matches [expectedRole], honoring [explicitRole]
/// first and falling back to canonical inference or custom type matching.
bool cockpitTargetMatchesRole(
  String? typeName, {
  String? explicitRole,
  Set<CockpitCommandType> supportedCommands = const <CockpitCommandType>{},
  CockpitControlState? control,
  required String expectedRole,
}) {
  final expected = cockpitCanonicalRole(expectedRole);
  if (expected.isEmpty) return false;

  final baseType = _baseTypeName(typeName);
  final trimmedExplicit = explicitRole?.trim();
  if (trimmedExplicit != null && trimmedExplicit.isNotEmpty) {
    final canonicalExplicit = cockpitCanonicalRole(trimmedExplicit);
    if (canonicalExplicit == expected ||
        trimmedExplicit.toLowerCase() == expectedRole.trim().toLowerCase()) {
      return true;
    }
    // Canonical explicit roles strictly override heuristic fallback so a
    // custom switch supporting tap does not match btn[...]. PopupMenuButton
    // stays addressable as both menu and button.
    if (_canonicalRolePrefixes.containsKey(canonicalExplicit)) {
      return expected == 'button' && baseType == 'popupmenubutton';
    }
    if (!_canonicalRolePrefixes.containsKey(expected)) {
      return baseType == expected || typeName?.trim().toLowerCase() == expected;
    }
    return false;
  }

  if (_canonicalRolePrefixes.containsKey(expected)) {
    final inferred = cockpitInferTargetRole(
      typeName: typeName,
      supportedCommands: supportedCommands,
      control: control,
    );
    if (inferred == expected) return true;
    // PopupMenuButton acts as both a menu trigger and a button.
    return expected == 'button' && baseType == 'popupmenubutton';
  }

  return baseType == expected || typeName?.trim().toLowerCase() == expected;
}

/// Returns whether an ancestor widget matches [expectedRole].
bool cockpitAncestorMatchesRole(
  String? typeName, {
  String? explicitRole,
  required String expectedRole,
}) => cockpitTargetMatchesRole(
  typeName,
  explicitRole: explicitRole,
  expectedRole: expectedRole,
);

const Set<String> _excludedTabTypes = <String>{
  'tabbar',
  'tabbarview',
  'tabcontroller',
};

const Set<String> _excludedModalTypes = <String>{
  'modalbarrier',
  'modalroute',
  'modalscope',
};

bool _isButtonType(String baseType, Set<CockpitCommandType> supportedCommands) {
  if (baseType.isEmpty) return false;
  if (_gestureButtonPrimitiveTypes.contains(baseType)) {
    return supportedCommands.contains(CockpitCommandType.tap);
  }
  if (_buttonTypes.contains(baseType)) {
    return true;
  }
  if (baseType.contains('button') &&
      !_excludedButtonTypes.contains(baseType) &&
      !_excludedButtonSuffixes.any(baseType.endsWith)) {
    return true;
  }
  return baseType == 'listtile' &&
      supportedCommands.contains(CockpitCommandType.tap);
}

String _baseTypeName(String? typeName) {
  if (typeName == null) return '';
  final trimmed = typeName.trim();
  if (trimmed.isEmpty) return '';
  final genericIndex = trimmed.indexOf('<');
  final base = genericIndex < 0 ? trimmed : trimmed.substring(0, genericIndex);
  return base.trim().toLowerCase();
}
