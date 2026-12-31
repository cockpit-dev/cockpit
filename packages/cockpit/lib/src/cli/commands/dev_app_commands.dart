import 'dart:convert';

import 'package:cockpit_protocol/cockpit_protocol.dart';

import '../cockpit_cli_runtime.dart';
import '../cockpit_dev_runtime.dart';
import 'dev_command_options.dart';

/// Invokes an app-registered action on the development session's app.
///
/// Arguments after the action name are either `key=value` pairs or exactly
/// one JSON object, so complex payloads travel without shell-quoting games:
///
/// ```sh
/// cockpit dev app-action setLocale locale=zh_Hant_TW
/// cockpit dev app-action setTheme palette='{"primary":"#2196F3"}'
/// cockpit dev app-action setTheme '{"primary":"#2196F3","contrast":0.8}'
/// ```
CockpitLeafCommand cockpitDevAppActionCommand(
  CockpitCliRuntime runtime,
  CockpitDevRuntime dev,
) => CockpitLeafCommand(
  runtime: runtime,
  name: 'app-action',
  description:
      'Invoke an app-registered action by name with key=value or JSON args.',
  invocationSuffix: 'ACTION [KEY=VALUE...] | ACTION [JSON]',
  example: 'cockpit dev app-action setLocale locale=zh_Hant_TW',
  defaultTimeout: const Duration(seconds: 30),
  configure: cockpitAddDevSessionOption,
  action: (arguments) async {
    if (arguments.rest.isEmpty) {
      throw const FormatException('dev app-action requires an action name.');
    }
    final name = arguments.rest.first.trim();
    if (name.isEmpty) {
      throw const FormatException('dev app-action requires an action name.');
    }
    final actionArguments = cockpitParseAppActionArguments(
      arguments.rest.skip(1),
    );
    return dev.runCommand(
      await runtime.resolveDevelopmentSession(arguments.option('session')),
      action: 'app-action',
      command: dev.command(
        type: CockpitCommandType.appAction,
        timeout: runtime.operationTimeout,
        parameters: <String, Object?>{
          'action': name,
          'arguments': ?actionArguments,
        },
      ),
    );
  },
);

CockpitLeafCommand cockpitDevDescribeAppCommand(
  CockpitCliRuntime runtime,
  CockpitDevRuntime dev,
) => CockpitLeafCommand(
  runtime: runtime,
  name: 'describe-app',
  description:
      'Read app-authored state, derived settings, and registered actions.',
  example: 'cockpit dev describe-app --namespace auth',
  defaultTimeout: const Duration(seconds: 30),
  configure: (parser) {
    cockpitAddDevSessionOption(parser);
    parser.addMultiOption(
      'namespace',
      help: 'Filter app-authored state contributors to this namespace.',
    );
  },
  action: (arguments) async {
    if (arguments.rest.isNotEmpty) {
      throw const FormatException('dev describe-app takes no arguments.');
    }
    final namespaces = arguments
        .multiOption('namespace')
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toList(growable: false);
    return dev.runCommand(
      await runtime.resolveDevelopmentSession(arguments.option('session')),
      action: 'describe-app',
      command: dev.command(
        type: CockpitCommandType.describeApp,
        timeout: runtime.operationTimeout,
        parameters: <String, Object?>{
          if (namespaces.isNotEmpty) 'namespaces': namespaces,
        },
      ),
    );
  },
);

CockpitLeafCommand cockpitDevInspectStyleCommand(
  CockpitCliRuntime runtime,
  CockpitDevRuntime dev,
) => CockpitLeafCommand(
  runtime: runtime,
  name: 'inspect-style',
  description:
      'Collect a bounded live style snapshot for the app or a matching selector.',
  invocationSuffix: '[SELECTOR]',
  example: 'cockpit dev inspect-style [key="title"] --max-nodes 50',
  defaultTimeout: const Duration(seconds: 30),
  configure: (parser) {
    cockpitAddDevSessionOption(parser);
    parser.addOption(
      'max-nodes',
      help: 'Maximum number of style nodes to emit (1-500).',
    );
  },
  action: (arguments) async {
    if (arguments.rest.length > 1) {
      throw const FormatException(
        'dev inspect-style accepts at most one selector.',
      );
    }
    final rawMaxNodes = arguments.option('max-nodes');
    final maxNodes = rawMaxNodes == null ? null : int.tryParse(rawMaxNodes);
    if (rawMaxNodes != null &&
        (maxNodes == null || maxNodes < 1 || maxNodes > 500)) {
      throw const FormatException('--max-nodes must be between 1 and 500.');
    }
    final rawSelector = arguments.rest.firstOrNull?.trim();
    final selector = rawSelector == null || rawSelector.isEmpty
        ? null
        : CockpitSelector.format(CockpitSelector.parse(rawSelector));
    final read = await dev.invokeRead(
      await runtime.resolveDevelopmentSession(arguments.option('session')),
      'ui.inspectStyle',
      <String, Object?>{'maxNodes': ?maxNodes, 'selector': ?selector},
    );
    final unavailable = read.unavailable;
    if (unavailable != null) {
      return dev.writeUnavailable(
        action: 'inspect-style',
        resolution: unavailable,
      );
    }
    final result = read.result!;
    return dev.writeOperation(
      action: 'inspect-style',
      session: read.session,
      result: result,
      state: result.output,
      changed: read.changed,
    );
  },
);

CockpitLeafCommand cockpitDevRoutesCommand(
  CockpitCliRuntime runtime,
  CockpitDevRuntime dev,
) => CockpitLeafCommand(
  runtime: runtime,
  name: 'routes',
  description: 'List app-registered routes and current route state.',
  example: 'cockpit dev routes',
  defaultTimeout: const Duration(seconds: 30),
  configure: cockpitAddDevSessionOption,
  action: (arguments) async {
    if (arguments.rest.isNotEmpty) {
      throw const FormatException('dev routes takes no arguments.');
    }
    return dev.runCommand(
      await runtime.resolveDevelopmentSession(arguments.option('session')),
      action: 'routes',
      command: dev.command(
        type: CockpitCommandType.describeRoutes,
        timeout: runtime.operationTimeout,
      ),
    );
  },
);

CockpitLeafCommand cockpitDevGotoCommand(
  CockpitCliRuntime runtime,
  CockpitDevRuntime dev,
) => CockpitLeafCommand(
  runtime: runtime,
  name: 'goto',
  description: 'Navigate to an app-registered route path.',
  invocationSuffix:
      'PATH [--query k=v] [--params JSON] [--mode push|replace|reset]',
  example: 'cockpit dev goto /tasks/42 --query tab=history --mode push',
  defaultTimeout: const Duration(seconds: 30),
  configure: (parser) {
    cockpitAddDevSessionOption(parser);
    parser
      ..addMultiOption('query', help: 'Query parameter in KEY=VALUE form.')
      ..addOption('params', help: 'Route params JSON object.')
      ..addOption(
        'mode',
        allowed: const <String>['push', 'replace', 'reset'],
        help: 'Navigation mode.',
      );
  },
  action: (arguments) async {
    if (arguments.rest.length != 1 || arguments.rest.single.trim().isEmpty) {
      throw const FormatException('dev goto requires exactly one route path.');
    }
    final path = arguments.rest.single.trim();
    final rawQuery = arguments.multiOption('query');
    final query = rawQuery.isEmpty ? null : _parseQueryPairs(rawQuery);
    final rawParams = arguments.option('params');
    Map<String, Object?>? params;
    if (rawParams != null) {
      final decoded = _decodeJson(rawParams, '--params');
      if (decoded is! Map<Object?, Object?>) {
        throw const FormatException('--params must decode to a JSON object.');
      }
      params = Map<String, Object?>.from(decoded);
    }
    final mode = arguments.option('mode');
    return dev.runCommand(
      await runtime.resolveDevelopmentSession(arguments.option('session')),
      action: 'goto',
      command: dev.command(
        type: CockpitCommandType.navigate,
        timeout: runtime.operationTimeout,
        parameters: <String, Object?>{
          'path': path,
          'query': ?query,
          'params': ?params,
          'mode': ?mode,
        },
      ),
    );
  },
);

CockpitLeafCommand cockpitDevActionsCommand(
  CockpitCliRuntime runtime,
  CockpitDevRuntime dev,
) => CockpitLeafCommand(
  runtime: runtime,
  name: 'actions',
  description: 'List app-registered control actions and their schemas.',
  example: 'cockpit dev actions',
  defaultTimeout: const Duration(seconds: 30),
  configure: cockpitAddDevSessionOption,
  action: (arguments) async {
    if (arguments.rest.isNotEmpty) {
      throw const FormatException('dev actions takes no arguments.');
    }
    return dev.runCommand(
      await runtime.resolveDevelopmentSession(arguments.option('session')),
      action: 'actions',
      command: dev.command(
        type: CockpitCommandType.describeActions,
        timeout: runtime.operationTimeout,
      ),
    );
  },
);

CockpitLeafCommand cockpitDevAssertCommand(
  CockpitCliRuntime runtime,
  CockpitDevRuntime dev,
) => CockpitLeafCommand(
  runtime: runtime,
  name: 'assert',
  description:
      'Verify live Flutter route, selector, text, world, error, and network invariants in one call.',
  example:
      'cockpit dev assert --route /settings --visible "Run check" --no-errors',
  defaultTimeout: const Duration(seconds: 30),
  configure: (parser) {
    cockpitAddDevSessionOption(parser);
    parser
      ..addOption('route', help: 'Require an exact current route match.')
      ..addMultiOption(
        'visible',
        help: 'Require each selector to resolve to a visible target.',
      )
      ..addMultiOption(
        'gone',
        help: 'Require each selector to match no visible target.',
      )
      ..addMultiOption(
        'text',
        help: 'Require each substring to appear in visible surface text.',
      )
      ..addMultiOption(
        'world-hit',
        help:
            'Require active world rule RULE_ID[:MIN] to have hits >= MIN (default 1).',
      )
      ..addFlag(
        'no-errors',
        negatable: false,
        help: 'Require zero runtime errors in the current reload generation.',
      )
      ..addFlag(
        'no-network-failures',
        negatable: false,
        help: 'Require zero failed network requests.',
      );
  },
  action: (arguments) async {
    if (arguments.rest.isNotEmpty) {
      throw const FormatException('dev assert takes no positional arguments.');
    }
    final routeParsed = arguments.wasParsed('route');
    final route = routeParsed ? (arguments.option('route') ?? '').trim() : null;
    if (routeParsed && route!.isEmpty) {
      throw const FormatException('--route cannot be empty.');
    }
    final visible = <CockpitLocator>[
      for (final raw in arguments.multiOption('visible'))
        CockpitSelector.parse(raw),
    ];
    final gone = <CockpitLocator>[
      for (final raw in arguments.multiOption('gone'))
        CockpitSelector.parse(raw),
    ];
    final text = <String>[
      for (final raw in arguments.multiOption('text'))
        _nonEmptyAssertValue(raw, '--text'),
    ];
    final worldHits = <({String ruleId, int minHits})>[
      for (final raw in arguments.multiOption('world-hit'))
        _parseWorldHitExpectation(raw),
    ];
    final noErrors = arguments.flag('no-errors');
    final noNetworkFailures = arguments.flag('no-network-failures');
    if (route == null &&
        visible.isEmpty &&
        gone.isEmpty &&
        text.isEmpty &&
        worldHits.isEmpty &&
        !noErrors &&
        !noNetworkFailures) {
      throw const FormatException(
        'dev assert requires at least one check option.',
      );
    }
    return dev.assertState(
      await runtime.resolveDevelopmentSession(arguments.option('session')),
      route: route,
      visible: visible,
      gone: gone,
      text: text,
      worldHits: worldHits,
      noErrors: noErrors,
      noNetworkFailures: noNetworkFailures,
    );
  },
);

String _nonEmptyAssertValue(String raw, String label) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    throw FormatException('$label cannot be empty.');
  }
  return trimmed;
}

({String ruleId, int minHits}) _parseWorldHitExpectation(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    throw const FormatException('--world-hit cannot be empty.');
  }
  final colon = trimmed.lastIndexOf(':');
  if (colon < 0) {
    return (ruleId: trimmed, minHits: 1);
  }
  final ruleId = trimmed.substring(0, colon).trim();
  final rawMin = trimmed.substring(colon + 1).trim();
  final minHits = int.tryParse(rawMin);
  if (ruleId.isEmpty || minHits == null || minHits < 1) {
    throw FormatException(
      '--world-hit expects RULE_ID or RULE_ID:MIN with positive MIN: $raw',
    );
  }
  return (ruleId: ruleId, minHits: minHits);
}

/// Parses the arguments that follow the action name.
///
/// A single argument that starts with `{` is treated as one JSON object;
/// everything else must be `key=value` pairs whose values coerce from JSON
/// scalars (numbers, booleans, nested objects) and fall back to plain
/// strings. Returns null when no arguments were passed so the command omits
/// the `arguments` parameter entirely.
Map<String, Object?>? cockpitParseAppActionArguments(Iterable<String> raw) {
  final values = raw.toList(growable: false);
  if (values.isEmpty) return null;
  if (values.length == 1 && values.single.trimLeft().startsWith('{')) {
    final decoded = _decodeJson(values.single, 'arguments');
    if (decoded is! Map) {
      throw const FormatException(
        'JSON app-action arguments must decode to an object.',
      );
    }
    return Map<String, Object?>.from(decoded);
  }
  if (values.any((value) => value.trimLeft().startsWith('{'))) {
    throw const FormatException(
      'A JSON object must be the only app-action argument; use key=value '
      'pairs or one JSON object.',
    );
  }
  final arguments = <String, Object?>{};
  for (final value in values) {
    final separator = value.indexOf('=');
    if (separator < 1) {
      throw FormatException(
        'App-action arguments must use KEY=VALUE syntax: $value',
      );
    }
    final key = value.substring(0, separator).trim();
    if (key.isEmpty) {
      throw FormatException('App-action argument keys cannot be empty: $value');
    }
    if (arguments.containsKey(key)) {
      throw FormatException('App-action argument "$key" was passed twice.');
    }
    arguments[key] = _coerceScalar(value.substring(separator + 1).trim());
  }
  return arguments;
}

Object? _coerceScalar(String value) {
  if (value.isEmpty) return value;
  final first = value[0];
  final jsonLike =
      first == '{' ||
      first == '[' ||
      first == '"' ||
      value == 'true' ||
      value == 'false' ||
      value == 'null' ||
      RegExp(r'^-?\d').hasMatch(value);
  if (!jsonLike) return value;
  try {
    return jsonDecode(value);
  } on FormatException {
    return value;
  }
}

Map<String, String> _parseQueryPairs(Iterable<String> raw) {
  final query = <String, String>{};
  for (final entry in raw) {
    final separator = entry.indexOf('=');
    if (separator < 1) {
      throw FormatException(
        '--query arguments must use KEY=VALUE syntax: $entry',
      );
    }
    final key = entry.substring(0, separator).trim();
    if (key.isEmpty) {
      throw FormatException('--query keys cannot be empty: $entry');
    }
    if (query.containsKey(key)) {
      throw FormatException('--query key "$key" was passed twice.');
    }
    query[key] = entry.substring(separator + 1);
  }
  return query;
}

Object _decodeJson(String source, String what) {
  try {
    return jsonDecode(source);
  } on FormatException catch (error) {
    throw FormatException('Invalid $what JSON: ${error.message}');
  }
}
