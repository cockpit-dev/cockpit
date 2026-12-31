import 'package:cockpit_protocol/cockpit_protocol.dart';

void main() {
  final viewport = CockpitViewportResizeRequest.fromJson(
    const <String, Object?>{'width': 800, 'height': 600},
  );
  final failedRequests = CockpitNetworkQuery(
    onlyFailures: true,
    uriContains: '/api/',
  );
  final world = CockpitWorld(
    world: 'settings-offline',
    unmatchedPolicy: CockpitWorldUnmatchedPolicy.fail,
    environment: CockpitWorldEnvironment(
      viewport: CockpitWorldViewport(
        width: 390,
        height: 844,
        devicePixelRatio: 3,
      ),
      brightness: 'dark',
      locale: 'en-US',
      disableAnimations: true,
    ),
    http: <CockpitWorldHttpRule>[
      CockpitWorldHttpRule(
        id: 'profile',
        method: 'GET',
        path: '/api/profile',
        status: 200,
        json: const <String, Object?>{'name': 'Alice'},
      ),
    ],
  );

  print(viewport.toJson());
  print(failedRequests.toJson());
  print(world.toJson());
}
