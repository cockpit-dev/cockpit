import 'dart:io';

import 'package:cockpit/src/supervisor/cockpit_daemon_discovery.dart';
import 'package:cockpit/src/supervisor/cockpit_windows_process_identity.dart';
import 'package:test/test.dart';

void main() {
  test('formatWindowsFileTimeUtc encodes unsigned 64-bit FILETIME values', () {
    expect(formatWindowsFileTimeUtc(lowDateTime: 0, highDateTime: 0), '0');
    expect(
      formatWindowsFileTimeUtc(
        lowDateTime: 0x00000001,
        highDateTime: 0x00000002,
      ),
      ((BigInt.from(2) << 32) | BigInt.from(1)).toString(),
    );
    expect(
      formatWindowsFileTimeUtc(
        lowDateTime: 0x89ABCDEF,
        highDateTime: 0x01DC7A10,
      ),
      '134116300362075631',
    );
    expect(
      formatWindowsFileTimeUtc(
        lowDateTime: 0xFFFFFFFF,
        highDateTime: 0xFFFFFFFF,
      ),
      '18446744073709551615',
    );
  });

  test('readWindowsProcessStartIdentity enforces platform and pid bounds', () {
    if (Platform.isWindows) {
      expect(readWindowsProcessStartIdentity(0), isNull);
      expect(readWindowsProcessStartIdentity(1), isNull);
      final current = readWindowsProcessStartIdentity(pid);
      expect(current, isNotNull);
      expect(current, matches(RegExp(r'^[1-9]\d*$')));
    } else {
      expect(
        () => readWindowsProcessStartIdentity(pid),
        throwsUnsupportedError,
      );
    }
  });

  test(
    'CockpitSystemProcessIdentityProbe reads current process identity',
    () async {
      const probe = CockpitSystemProcessIdentityProbe();
      expect(await probe.readStartIdentity(0), isNull);
      expect(await probe.readStartIdentity(1), isNull);
      final identity = await probe.current();
      expect(identity, isNotEmpty);
      if (Platform.isWindows) {
        expect(identity, matches(RegExp(r'^[1-9]\d*$')));
      }
    },
  );
}
