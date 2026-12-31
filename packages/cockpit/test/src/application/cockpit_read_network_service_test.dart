import 'package:cockpit/src/application/cockpit_read_network_service.dart';
import 'package:cockpit/src/application/cockpit_session_registry.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

void main() {
  test(
    'reports available=false when snapshot omits network telemetry',
    () async {
      final service = CockpitReadNetworkService(
        registry: CockpitSessionRegistry(),
        readSnapshot: (_, _) async => CockpitRemoteSnapshotResponse(
          snapshot: CockpitSnapshot(routeName: '/home'),
        ),
      );

      final result = await service.read(
        CockpitReadNetworkRequest(baseUri: Uri.parse('http://127.0.0.1:47331')),
      );

      expect(result.available, isFalse);
      expect(result.summary.failureCount, 0);
      expect(result.toJson()['available'], isFalse);
    },
  );

  test(
    'reports available=true when snapshot carries network telemetry',
    () async {
      final service = CockpitReadNetworkService(
        registry: CockpitSessionRegistry(),
        readSnapshot: (_, _) async => CockpitRemoteSnapshotResponse(
          snapshot: CockpitSnapshot(
            routeName: '/home',
            network: CockpitNetworkSnapshot(
              totalEntryCount: 1,
              failureCount: 0,
              entries: const <CockpitNetworkEntry>[],
            ),
          ),
        ),
      );

      final result = await service.read(
        CockpitReadNetworkRequest(baseUri: Uri.parse('http://127.0.0.1:47331')),
      );

      expect(result.available, isTrue);
      expect(result.toJson()['available'], isTrue);
    },
  );
}
