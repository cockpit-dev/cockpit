import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

void main() {
  test('snapshot target round-trips overlay coverage', () {
    final target = CockpitSnapshotTarget(
      registrationId: 'native.page-action',
      keyValue: 'page-action',
      text: 'Open dialog',
      routeName: '/page',
      visible: false,
      coveredByOverlay: true,
    );

    final decoded = CockpitSnapshotTarget.fromJson(target.toJson());

    expect(decoded, target);
    expect(target.toJson()['coveredByOverlay'], isTrue);
  });

  test('snapshot target omits overlay coverage when not covered', () {
    final target = CockpitSnapshotTarget(
      registrationId: 'native.dialog-action',
      routeName: '/page',
    );

    expect(target.toJson().containsKey('coveredByOverlay'), isFalse);
    expect(
      CockpitSnapshotTarget.fromJson(target.toJson()).coveredByOverlay,
      isFalse,
    );
  });

  test('snapshot target decodes legacy payloads without overlay coverage', () {
    final decoded = CockpitSnapshotTarget.fromJson(const <String, Object?>{
      'registrationId': 'native.legacy',
      'routeName': '/page',
      'supportedCommands': <String>['tap'],
    });

    expect(decoded.coveredByOverlay, isFalse);
    expect(decoded.visible, isTrue);
  });

  test('CockpitTarget propagates role into snapshot target and equality', () {
    const switchTarget = CockpitTarget(
      registrationId: 'native.dark-switch',
      typeName: 'BrandSwitch',
      role: 'switch',
      text: 'Dark mode',
      routeName: '/settings',
      supportedCommands: <CockpitCommandType>{CockpitCommandType.tap},
    );
    const buttonTarget = CockpitTarget(
      registrationId: 'native.dark-switch',
      typeName: 'BrandSwitch',
      role: 'button',
      text: 'Dark mode',
      routeName: '/settings',
      supportedCommands: <CockpitCommandType>{CockpitCommandType.tap},
    );

    expect(switchTarget == buttonTarget, isFalse);
    expect(switchTarget.toSnapshotTarget().role, 'switch');
    expect(
      CockpitSnapshotTarget.fromJson(switchTarget.toSnapshotTarget().toJson()),
      switchTarget.toSnapshotTarget(),
    );
  });

  test('snapshot target and ancestor round-trip role and omit when null', () {
    final target = CockpitSnapshotTarget(
      registrationId: 'native.chart-bar',
      typeName: 'CustomPaint',
      role: 'chartBar',
      text: 'urgent priority bar',
      routeName: '/board',
      ancestors: const <CockpitSnapshotAncestor>[
        CockpitSnapshotAncestor(
          typeName: 'CockpitTargetMeta',
          role: 'dialog',
          textPreview: 'Confirm trade',
        ),
        CockpitSnapshotAncestor(typeName: 'Card'),
      ],
    );

    final json = target.toJson();
    expect(json['role'], 'chartBar');
    final ancestors = (json['ancestors']! as List<Object?>)
        .cast<Map<String, Object?>>();
    expect(ancestors.first['role'], 'dialog');
    expect(ancestors.last.containsKey('role'), isFalse);

    final decoded = CockpitSnapshotTarget.fromJson(json);
    expect(decoded, target);
    expect(decoded.role, 'chartBar');
    expect(decoded.ancestors.first.role, 'dialog');
    expect(decoded.ancestors.last.role, isNull);

    final legacy = CockpitSnapshotTarget.fromJson(const <String, Object?>{
      'registrationId': 'native.legacy-role',
      'routeName': '/board',
      'ancestors': <Object?>[
        <String, Object?>{'typeName': 'AlertDialog'},
      ],
    });
    expect(legacy.role, isNull);
    expect(legacy.toJson().containsKey('role'), isFalse);
    expect(legacy.ancestors.single.role, isNull);
  });
}
