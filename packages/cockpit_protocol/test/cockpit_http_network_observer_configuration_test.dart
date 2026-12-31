import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

void main() {
  test('network diagnostics redact and retain captured bodies by default', () {
    const safe = CockpitHttpNetworkObserverConfiguration();
    const raw = CockpitHttpNetworkObserverConfiguration(redact: false);
    final modified = safe.copyWith(
      retainCapturedBodies: false,
      maxCapturedBodyBytes: 2048,
      maxCapturedBodyEntries: 8,
    );

    expect(safe.redact, isTrue);
    expect(safe.retainCapturedBodies, isTrue);
    expect(safe.maxCapturedBodyBytes, 1 << 20);
    expect(safe.maxCapturedBodyEntries, 64);
    expect(raw.redact, isFalse);
    expect(safe, isNot(raw));
    expect(modified.retainCapturedBodies, isFalse);
    expect(modified.maxCapturedBodyBytes, 2048);
    expect(modified.maxCapturedBodyEntries, 8);
    expect(modified, isNot(safe));
    expect(modified.hashCode, isNot(safe.hashCode));
    expect(
      modified,
      safe.copyWith(
        retainCapturedBodies: false,
        maxCapturedBodyBytes: 2048,
        maxCapturedBodyEntries: 8,
      ),
    );
    expect(
      () => CockpitHttpNetworkObserverConfiguration(maxCapturedBodyBytes: -1),
      throwsA(isA<AssertionError>()),
    );
    expect(
      () => CockpitHttpNetworkObserverConfiguration(maxCapturedBodyEntries: -1),
      throwsA(isA<AssertionError>()),
    );
  });
}
