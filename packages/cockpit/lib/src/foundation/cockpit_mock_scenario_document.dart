import 'package:cockpit_protocol/cockpit_protocol.dart';

import 'cockpit_structured_input.dart';

/// Decodes a mock scenario document.
///
/// A scenario is the same JSON, YAML, or LON whether it reaches Cockpit
/// through `cockpit dev mock --file`, `mock.apply`, or a `mock` case step.
/// Throws a [FormatException] that names [path] when [source] does not hold
/// a scenario.
CockpitMockScenario cockpitDecodeMockScenario(
  String source, {
  required String path,
}) {
  final document = decodeCockpitStructuredInput(source);
  if (document is! Map<Object?, Object?>) {
    throw FormatException('A mock scenario must be an object at $path.');
  }
  return CockpitMockScenario.fromJson(
    Map<String, Object?>.from(document),
    path: path,
  );
}
