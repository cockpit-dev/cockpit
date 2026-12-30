import 'package:cockpit/src/system_control/cockpit_linux_at_spi_tree.dart';
import 'package:dbus/dbus.dart';
import 'package:test/test.dart';

void main() {
  test('reads AT-SPI interfaces through the protocol method', () async {
    String? capturedInterface;
    String? capturedMethod;
    List<DBusValue>? capturedValues;
    DBusSignature? capturedReplySignature;

    final interfaces = await cockpitReadLinuxAtSpiInterfaces((
      interface,
      method,
      values, {
      replySignature,
    }) async {
      capturedInterface = interface;
      capturedMethod = method;
      capturedValues = values;
      capturedReplySignature = replySignature;
      return DBusMethodSuccessResponse(<DBusValue>[
        DBusArray.string(<String>[
          'org.a11y.atspi.Component',
          'org.a11y.atspi.Action',
        ]),
      ]);
    });

    expect(capturedInterface, 'org.a11y.atspi.Accessible');
    expect(capturedMethod, 'GetInterfaces');
    expect(capturedValues, isEmpty);
    expect(capturedReplySignature, DBusSignature('as'));
    expect(interfaces, <String>{'Component', 'Action'});
  });

  test(
    'falls back to canonical AT-SPI role when role names are unavailable',
    () async {
      final calls = <String>[];

      final role = await cockpitReadLinuxAtSpiRole((
        interface,
        method,
        values, {
        replySignature,
      }) async {
        calls.add(method);
        if (method == 'GetRoleName') throw StateError('optional method absent');
        expect(interface, 'org.a11y.atspi.Accessible');
        expect(values, isEmpty);
        expect(replySignature, DBusSignature('u'));
        return DBusMethodSuccessResponse(<DBusValue>[DBusUint32(43)]);
      });

      expect(calls, <String>['GetRoleName', 'GetRole']);
      expect(role, 'button');
    },
  );

  test(
    'cockpitAssembleLinuxAtSpiTree preserves sibling order at every depth',
    () {
      final tree = cockpitAssembleLinuxAtSpiTree(
        <({int? parent, Map<String, Object?> node})>[
          (
            parent: null,
            node: <String, Object?>{
              'name': 'root',
              'children': <Map<String, Object?>>[],
            },
          ),
          (
            parent: 0,
            node: <String, Object?>{
              'name': 'first',
              'children': <Map<String, Object?>>[],
            },
          ),
          (
            parent: 0,
            node: <String, Object?>{
              'name': 'second',
              'children': <Map<String, Object?>>[],
            },
          ),
          (
            parent: 0,
            node: <String, Object?>{
              'name': 'third',
              'children': <Map<String, Object?>>[],
            },
          ),
          (
            parent: 1,
            node: <String, Object?>{
              'name': 'first-a',
              'children': <Map<String, Object?>>[],
            },
          ),
          (
            parent: 1,
            node: <String, Object?>{
              'name': 'first-b',
              'children': <Map<String, Object?>>[],
            },
          ),
        ],
      );

      final rootChildren = tree['children'] as List<Map<String, Object?>>;
      expect(rootChildren.map((child) => child['name']).toList(), <Object?>[
        'first',
        'second',
        'third',
      ]);
      final firstChildren =
          rootChildren.first['children'] as List<Map<String, Object?>>;
      expect(firstChildren.map((child) => child['name']).toList(), <Object?>[
        'first-a',
        'first-b',
      ]);
    },
  );
}
