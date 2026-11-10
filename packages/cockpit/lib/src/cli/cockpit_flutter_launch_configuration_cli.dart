import 'package:args/args.dart';

import '../session/cockpit_flutter_launch_configuration.dart';

void cockpitAddFlutterLaunchConfigurationOptions(ArgParser parser) {
  parser
    ..addMultiOption(
      'dart-define',
      help:
          'Repeatable Flutter --dart-define KEY=VALUE. '
          'FLUTTER_COCKPIT_* keys are reserved.',
      splitCommas: false,
    )
    ..addMultiOption(
      'dart-define-from-file',
      help: 'Repeatable Flutter --dart-define-from-file path.',
      splitCommas: false,
    )
    ..addMultiOption(
      'flutter-arg',
      help:
          'Repeatable additional Flutter tool argument. Structured launch '
          'options and Cockpit control arguments cannot be overridden.',
      splitCommas: false,
    )
    ..addMultiOption(
      'flutter-command',
      help:
          'Repeatable Flutter invocation prefix that replaces the bare '
          'flutter executable for every development launch call '
          '(devices, --version, run, attach). Quote multi-word prefixes '
          'such as "fvm flutter" or "mise exec -- flutter".',
      splitCommas: false,
    )
    ..addMultiOption(
      'env',
      help:
          'Repeatable non-secret child-process environment override as '
          'KEY=VALUE. Values are never persisted.',
      splitCommas: false,
    )
    ..addFlag(
      'enable-interaction-recorder',
      defaultsTo: false,
      help: 'Start the app with the in-app interaction recorder enabled.',
    );
}

Map<String, Object?>? cockpitReadFlutterLaunchConfiguration(
  ArgResults arguments,
) {
  final configuration = CockpitFlutterLaunchConfiguration(
    dartDefines: arguments.multiOption('dart-define'),
    dartDefineFromFiles: arguments.multiOption('dart-define-from-file'),
    flutterArgs: <String>[
      for (final value in arguments.multiOption('flutter-arg'))
        ...cockpitParseFlutterArgumentString(value),
    ],
    flutterCommand: <String>[
      for (final value in arguments.multiOption('flutter-command'))
        ...cockpitParseFlutterArgumentString(value),
    ],
    environment: _environment(arguments.multiOption('env')),
    enableInteractionRecorder: arguments.flag('enable-interaction-recorder'),
  );
  return configuration.isEmpty
      ? null
      : configuration.toJson(includeEnvironmentValues: true);
}

Map<String, String> _environment(List<String> values) {
  final result = <String, String>{};
  for (final value in values) {
    final separator = value.indexOf('=');
    if (separator <= 0) {
      throw FormatException('--env must use KEY=VALUE syntax: $value');
    }
    result[value.substring(0, separator)] = value.substring(separator + 1);
  }
  return result;
}
