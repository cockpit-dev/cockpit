/// The dart define that carries the mock scenario Cockpit launched an app
/// with.
///
/// Its value is the JSON of a `CockpitMockScenario`. The app installs it
/// before `runApp`, so its very first requests are already answered.
const String cockpitMockScenarioDartDefineName =
    'FLUTTER_COCKPIT_MOCK_SCENARIO';
