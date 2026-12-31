import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';

import '../cockpit_cli_runtime.dart';
import '../cockpit_cli_timeout.dart';
import '../cockpit_cli_output.dart';
import '../cockpit_dev_world.dart';
import '../cockpit_dev_network.dart';
import '../cockpit_dev_runtime.dart';
import '../cockpit_dev_start.dart';
import '../cockpit_flutter_launch_configuration_cli.dart';
import 'dev_command_options.dart';
import 'dev_app_commands.dart';
import 'dev_interaction_commands.dart';
import 'dev_screenshot_command.dart';

final class CockpitDevCommand extends Command<int> {
  CockpitDevCommand(this.runtime) {
    final dev = CockpitDevRuntime(runtime);
    addSubcommand(_start(runtime));
    addSubcommand(_use(runtime, dev));
    addSubcommand(_read(runtime, dev, name: 'status'));
    addSubcommand(_inspect(runtime, dev));
    addSubcommand(_tree(runtime, dev));
    addSubcommand(cockpitDevTapCommand(runtime, dev));
    addSubcommand(cockpitDevHoverCommand(runtime, dev));
    addSubcommand(cockpitDevWheelCommand(runtime, dev));
    addSubcommand(cockpitDevHoldCommand(runtime, dev));
    addSubcommand(cockpitDevDoubleCommand(runtime, dev));
    addSubcommand(cockpitDevDragCommand(runtime, dev));
    addSubcommand(cockpitDevFlingCommand(runtime, dev));
    addSubcommand(cockpitDevSwipeCommand(runtime, dev));
    addSubcommand(cockpitDevPinchCommand(runtime, dev));
    addSubcommand(cockpitDevRotateCommand(runtime, dev));
    addSubcommand(cockpitDevPanCommand(runtime, dev));
    addSubcommand(cockpitDevMultiTouchCommand(runtime, dev));
    addSubcommand(cockpitDevIncreaseCommand(runtime, dev));
    addSubcommand(cockpitDevDecreaseCommand(runtime, dev));
    addSubcommand(cockpitDevTypeCommand(runtime, dev));
    addSubcommand(cockpitDevFocusCommand(runtime, dev));
    addSubcommand(cockpitDevClearCommand(runtime, dev));
    addSubcommand(cockpitDevCopyCommand(runtime, dev));
    addSubcommand(cockpitDevPasteCommand(runtime, dev));
    addSubcommand(cockpitDevSelectCommand(runtime, dev));
    addSubcommand(cockpitDevPressCommand(runtime, dev));
    addSubcommand(cockpitDevBackCommand(runtime, dev));
    addSubcommand(cockpitDevDismissCommand(runtime, dev));
    addSubcommand(cockpitDevRecoverCommand(runtime, dev));
    addSubcommand(cockpitDevOpenCommand(runtime, dev));
    addSubcommand(cockpitDevScrollCommand(runtime, dev));
    addSubcommand(cockpitDevWaitCommand(runtime, dev));
    addSubcommand(cockpitDevAssertCommand(runtime, dev));
    addSubcommand(_watch(runtime, dev));
    addSubcommand(_viewport(runtime, dev));
    addSubcommand(cockpitDevScreenshotCommand(runtime, dev));
    addSubcommand(_network(runtime, dev));
    addSubcommand(_world(runtime, dev));
    for (final action in const <String>['reload', 'restart', 'stop']) {
      addSubcommand(_lifecycle(runtime, dev, action));
    }
    addSubcommand(cockpitDevDescribeAppCommand(runtime, dev));
    addSubcommand(cockpitDevInspectStyleCommand(runtime, dev));
    addSubcommand(cockpitDevRoutesCommand(runtime, dev));
    addSubcommand(cockpitDevGotoCommand(runtime, dev));
    addSubcommand(cockpitDevActionsCommand(runtime, dev));
    addSubcommand(cockpitDevAppActionCommand(runtime, dev));
    addSubcommand(_read(runtime, dev, name: 'diagnose'));
  }

  final CockpitCliRuntime runtime;

  @override
  String get name => 'dev';

  @override
  String get description =>
      'Develop and debug Flutter apps through short isolated sessions.';
}

CockpitLeafCommand _start(CockpitCliRuntime runtime) => CockpitLeafCommand(
  runtime: runtime,
  name: 'start',
  description: 'Start or reconnect the current Flutter development app.',
  invocationSuffix: '[ENTRYPOINT] [arguments]',
  example: 'cockpit dev start',
  defaultTimeout: const Duration(minutes: 20),
  maximumTimeout: const Duration(minutes: 31),
  configure: (parser) {
    cockpitAddDevSessionOption(parser);
    parser
      ..addOption('platform')
      ..addOption('device')
      ..addOption('flavor')
      ..addOption(
        'world',
        help: 'Path to a cockpit.world/v1 YAML, JSON, or LON file.',
      )
      ..addFlag(
        'wait-device',
        negatable: false,
        help: 'Wait for a busy device instead of failing immediately.',
      )
      ..addFlag(
        'isolated',
        negatable: false,
        help:
            'Skip global host-coordinator waiting for isolated CI containers.',
      )
      ..addOption(
        'auth',
        help: 'Require this authentication token for the remote bridge.',
        valueHelp: 'TOKEN',
      )
      ..addFlag(
        'no-auth',
        defaultsTo: false,
        help: 'Disable remote bridge authentication explicitly.',
      );
    cockpitAddFlutterLaunchConfigurationOptions(parser);
  },
  action: (arguments) async {
    if (arguments.rest.length > 1) {
      throw const FormatException(
        'dev start accepts at most one Flutter entrypoint.',
      );
    }
    final authSelection = _readDevStartAuthSelection(arguments);
    return CockpitDevStartService(runtime).start(
      CockpitDevStartRequest(
        sessionReference: arguments.option('session'),
        entrypoint: arguments.rest.firstOrNull,
        platform: arguments.option('platform'),
        deviceId: arguments.option('device'),
        flavor: arguments.option('flavor'),
        worldPath: arguments.option('world'),
        waitDevice: arguments.flag('wait-device'),
        isolated: arguments.flag('isolated'),
        launchConfiguration: cockpitReadFlutterLaunchConfiguration(arguments),
        authenticationEnabled: authSelection?.enabled,
        authToken: authSelection?.token,
        launchTimeoutMilliseconds: runtime
            .operationBudget(maximum: const Duration(minutes: 30))
            .inMilliseconds,
      ),
    );
  },
);

CockpitLeafCommand _use(CockpitCliRuntime runtime, CockpitDevRuntime dev) =>
    CockpitLeafCommand(
      runtime: runtime,
      name: 'use',
      description: 'Select a development session for its Flutter project.',
      invocationSuffix: 'HANDLE [arguments]',
      example: 'cockpit dev use 2',
      action: (arguments) async {
        if (arguments.rest.length != 1) {
          throw const FormatException('dev use requires one session handle.');
        }
        final session = await runtime.selectDevelopmentSession(
          arguments.rest.single,
        );
        return dev.writeEnvelope(
          action: 'use',
          session: session,
          ok: true,
          state: <String, Object?>{'lifecycle': session.lifecycle},
          changed: 'selected',
        );
      },
    );

CockpitLeafCommand _read(
  CockpitCliRuntime runtime,
  CockpitDevRuntime dev, {
  required String name,
}) => CockpitLeafCommand(
  runtime: runtime,
  name: name,
  description: name == 'status'
      ? 'Read the current Flutter development session state.'
      : 'Collect bounded Flutter UI, log, error, and network diagnostics.',
  example: 'cockpit dev $name',
  configure: cockpitAddDevSessionOption,
  action: (arguments) async => dev.status(
    await runtime.resolveDevelopmentSession(arguments.option('session')),
    diagnose: name == 'diagnose',
  ),
);

CockpitLeafCommand _inspect(CockpitCliRuntime runtime, CockpitDevRuntime dev) =>
    CockpitLeafCommand(
      runtime: runtime,
      name: 'inspect',
      description: 'List or search mounted Flutter targets with selectors.',
      invocationSuffix: '[QUERY] [arguments]',
      example: 'cockpit dev inspect "Save changes"',
      configure: cockpitAddDevSessionOption,
      action: (arguments) async {
        if (arguments.rest.length > 1) {
          throw const FormatException('dev inspect accepts at most one query.');
        }
        return dev.inspect(
          await runtime.resolveDevelopmentSession(arguments.option('session')),
          query: arguments.rest.firstOrNull,
        );
      },
    );

CockpitLeafCommand _tree(CockpitCliRuntime runtime, CockpitDevRuntime dev) =>
    CockpitLeafCommand(
      runtime: runtime,
      name: 'tree',
      description: 'List targets or export the mounted Flutter widget tree.',
      example: 'cockpit dev tree --view full',
      configure: (parser) {
        cockpitAddDevSessionOption(parser);
        parser.addOption(
          'max-nodes',
          help: 'Override the selected tree profile node limit.',
        );
        parser.addOption(
          'under',
          help: 'Limit the tree to one mounted selector and its descendants.',
        );
        parser.addOption(
          'depth',
          help: 'Limit emitted descendants relative to the tree root (0-256).',
        );
      },
      action: (arguments) async {
        final rawMaxNodes = arguments.option('max-nodes');
        final maxNodes = rawMaxNodes == null ? null : int.tryParse(rawMaxNodes);
        if (rawMaxNodes != null &&
            (maxNodes == null || maxNodes < 1 || maxNodes > 500000)) {
          throw const FormatException(
            '--max-nodes must be between 1 and 500000.',
          );
        }
        if (maxNodes != null &&
            runtime.outputSelection.view == CockpitCliOutputView.brief) {
          throw const FormatException(
            '--max-nodes requires --view more or --view full.',
          );
        }
        final rawUnder = arguments.option('under');
        final under = rawUnder == null ? null : CockpitSelector.parse(rawUnder);
        final rawDepth = arguments.option('depth');
        final depth = rawDepth == null ? null : int.tryParse(rawDepth);
        if (rawDepth != null && (depth == null || depth < 0 || depth > 256)) {
          throw const FormatException('--depth must be between 0 and 256.');
        }
        if ((under != null || depth != null) &&
            runtime.outputSelection.view == CockpitCliOutputView.brief) {
          throw const FormatException(
            '--under and --depth require --view more or --view full.',
          );
        }
        if (runtime.outputSelection.view != CockpitCliOutputView.brief &&
            !arguments.wasParsed('format') &&
            !arguments.wasParsed('output')) {
          runtime.configureOutput(
            command: 'dev.tree',
            selection: CockpitCliOutputSelection(
              format: CockpitCliFormat.path,
              view: runtime.outputSelection.view,
            ),
          );
        }
        return dev.tree(
          await runtime.resolveDevelopmentSession(arguments.option('session')),
          maxNodes: maxNodes,
          under: under,
          depth: depth,
        );
      },
    );

CockpitLeafCommand _lifecycle(
  CockpitCliRuntime runtime,
  CockpitDevRuntime dev,
  String action,
) => CockpitLeafCommand(
  runtime: runtime,
  name: action,
  description: switch (action) {
    'reload' => 'Hot reload the current Flutter development app.',
    'restart' => 'Hot restart the current Flutter development app.',
    _ => 'Stop the current Flutter development app.',
  },
  example: 'cockpit dev $action',
  defaultTimeout: action == 'restart'
      ? const Duration(minutes: 5)
      : const Duration(minutes: 2),
  maximumTimeout: const Duration(minutes: 10),
  configure: cockpitAddDevSessionOption,
  action: (arguments) async => dev.lifecycle(
    await runtime.resolveDevelopmentSession(arguments.option('session')),
    action,
  ),
);

CockpitLeafCommand _viewport(
  CockpitCliRuntime runtime,
  CockpitDevRuntime dev,
) => CockpitLeafCommand(
  runtime: runtime,
  name: 'viewport',
  description: 'Resize the Flutter viewport in logical pixels.',
  invocationSuffix: 'WIDTHxHEIGHT [arguments]',
  example: 'cockpit dev viewport 800x600',
  configure: cockpitAddDevSessionOption,
  action: (arguments) async {
    if (arguments.rest.length != 1) {
      throw const FormatException('dev viewport requires WIDTHxHEIGHT.');
    }
    final match = RegExp(
      r'^(\d{1,4})x(\d{1,4})$',
      caseSensitive: false,
    ).firstMatch(arguments.rest.single);
    if (match == null) {
      throw const FormatException('Viewport must use WIDTHxHEIGHT syntax.');
    }
    final width = _integer(match.group(1)!);
    final height = _integer(match.group(2)!);
    if (width < 200 || width > 8192 || height < 200 || height > 8192) {
      throw const FormatException(
        'Viewport width and height must be between 200 and 8192.',
      );
    }
    return dev.resizeViewport(
      await runtime.resolveDevelopmentSession(arguments.option('session')),
      width: width,
      height: height,
    );
  },
);

CockpitLeafCommand _watch(
  CockpitCliRuntime runtime,
  CockpitDevRuntime dev,
) => CockpitLeafCommand(
  runtime: runtime,
  name: 'watch',
  description: 'Monitor compact Flutter surface changes for a bounded period.',
  invocationSuffix: '[QUERY] [arguments]',
  example: 'cockpit dev watch "Loading" --for 5s',
  defaultTimeout: const Duration(seconds: 30),
  maximumTimeout: const Duration(minutes: 30),
  configure: (parser) {
    cockpitAddDevSessionOption(parser);
    parser
      ..addOption('for', defaultsTo: '5s', help: 'Observation duration.')
      ..addOption('every', defaultsTo: '200ms', help: 'Sampling interval.')
      ..addOption('max-events', defaultsTo: '64')
      ..addOption(
        'quiet',
        help: 'Stop after this quiet window once a change has been observed.',
      );
  },
  action: (arguments) async {
    if (arguments.rest.length > 1) {
      throw const FormatException('dev watch accepts at most one query.');
    }
    final duration = cockpitParseDuration(arguments.option('for')!);
    final interval = cockpitParseDuration(arguments.option('every')!);
    final maxEvents = int.tryParse(arguments.option('max-events')!);
    if (maxEvents == null || maxEvents < 1 || maxEvents > 1000) {
      throw const FormatException('--max-events must be between 1 and 1000.');
    }
    final quietRaw = arguments.option('quiet');
    final quiet = quietRaw == null ? null : cockpitParseDuration(quietRaw);
    if (quiet != null && quiet >= duration) {
      throw const FormatException('--quiet must be shorter than --for.');
    }
    return dev.watch(
      await runtime.resolveDevelopmentSession(arguments.option('session')),
      query: arguments.rest.firstOrNull,
      duration: duration,
      interval: interval,
      maxEvents: maxEvents,
      quiet: quiet,
    );
  },
);

CockpitLeafCommand _network(
  CockpitCliRuntime runtime,
  CockpitDevRuntime dev,
) => CockpitLeafCommand(
  runtime: runtime,
  name: 'network',
  description: 'Read bounded HTTP and WebSocket activity or save HTTP bodies.',
  invocationSuffix: '[REQUEST] [arguments]',
  example: 'cockpit dev network 37 --body response',
  defaultTimeout: const Duration(minutes: 2),
  maximumTimeout: const Duration(minutes: 10),
  configure: (parser) {
    cockpitAddDevSessionOption(parser);
    parser
      ..addOption('before', help: 'Read requests older than this numeric ID.')
      ..addOption('limit', defaultsTo: '12', help: 'Maximum recent rows.')
      ..addFlag(
        'failures',
        negatable: false,
        help: 'Show failed requests only.',
      )
      ..addOption('method', help: 'Filter by HTTP method.')
      ..addOption('uri', help: 'Filter by URI substring.')
      ..addOption(
        'body',
        allowed: const <String>['request', 'response', 'both'],
        help: 'Save complete/current HTTP body files.',
      )
      ..addFlag(
        'raw',
        negatable: false,
        help: 'Keep sensitive text and binary bytes in saved body files.',
      );
  },
  action: (arguments) async {
    if (arguments.rest.length > 1) {
      throw const FormatException(
        'dev network accepts at most one request ID.',
      );
    }
    final requestId = arguments.rest.firstOrNull;
    final body = arguments.option('body');
    final before = arguments.option('before');
    _validateNetworkId(requestId, 'request ID');
    _validateNetworkId(before, '--before');
    final limit = _integer(arguments.option('limit')!);
    if (limit < 1 || limit > 100) {
      throw const FormatException('--limit must be between 1 and 100.');
    }
    if (requestId != null && before != null) {
      throw const FormatException(
        'A request ID cannot be combined with --before.',
      );
    }
    if (body != null && requestId == null) {
      throw const FormatException('--body requires a request ID.');
    }
    if (arguments.flag('raw') && body == null) {
      throw const FormatException('--raw requires --body.');
    }
    final pathOutput = runtime.outputSelection.format == CockpitCliFormat.path;
    if (pathOutput && (body == null || body == 'both')) {
      throw const FormatException(
        '--format path requires one request or response body.',
      );
    }
    return CockpitDevNetworkService(runtime, dev).read(
      sessionReference: arguments.option('session'),
      requestId: requestId,
      before: before,
      limit: limit,
      failuresOnly: arguments.flag('failures'),
      method: arguments.option('method'),
      uriContains: arguments.option('uri'),
      body: body,
      raw: arguments.flag('raw'),
    );
  },
);

void _validateNetworkId(String? value, String name) {
  if (value != null && !RegExp(r'^[1-9][0-9]{0,18}$').hasMatch(value)) {
    throw FormatException('$name must be a positive numeric request ID.');
  }
}

CockpitLeafCommand _world(
  CockpitCliRuntime runtime,
  CockpitDevRuntime dev,
) => CockpitLeafCommand(
  runtime: runtime,
  name: 'world',
  description:
      'Apply, clear, capture, or report the deterministic cockpit.world/v1 '
      'world for a dev session.',
  invocationSuffix: '[apply|clear|status|capture] [arguments]',
  example: 'cockpit dev world apply --file cockpit/worlds/checkout-error.yaml',
  configure: (parser) {
    cockpitAddDevSessionOption(parser);
    parser
      ..addOption('file', help: 'World file as YAML, JSON, or LON.')
      ..addOption('input', help: 'World document as LON, JSON, or YAML.')
      ..addOption('name', help: 'World name for `capture`.')
      ..addOption('out', help: 'Output YAML file path for `capture`.')
      ..addMultiOption(
        'exclude-host',
        help: 'Exclude matching host or host:port during `capture`.',
      )
      ..addFlag(
        'include-binary',
        negatable: false,
        help: 'Include binary HTTP responses during `capture`.',
      )
      ..addFlag(
        'include-assets',
        negatable: false,
        help:
            'Write binary and oversized HTTP response bodies to sibling asset '
            'files referenced by bodyFile during `capture`.',
      )
      ..addFlag(
        'transient',
        negatable: false,
        help:
            'Keep the change to this run of the app. Without it the change '
            'also applies to future launches of the target.',
      );
  },
  action: (arguments) async {
    if (arguments.rest.length > 1) {
      throw const FormatException('dev world accepts at most one sub-action.');
    }
    final action = arguments.rest.firstOrNull;
    final file = arguments.option('file');
    final input = arguments.option('input');
    final name = arguments.option('name');
    final out = arguments.option('out');
    final excludedHosts = arguments.multiOption('exclude-host').toSet();
    final includeBinary = arguments.flag('include-binary');
    final includeAssets = arguments.flag('include-assets');
    final sessionReference = arguments.option('session');
    final persist = !arguments.flag('transient');
    final service = CockpitDevWorldService(runtime, dev);
    if (action != 'capture' &&
        (name != null ||
            out != null ||
            excludedHosts.isNotEmpty ||
            includeBinary ||
            includeAssets)) {
      throw const FormatException(
        '--name, --out, --exclude-host, --include-binary, and '
        '--include-assets are supported only with `dev world capture`.',
      );
    }
    return switch (action) {
      'clear' => () {
        if (file != null || input != null) {
          throw const FormatException('dev world clear takes no world input.');
        }
        return service.clear(
          sessionReference: sessionReference,
          persist: persist,
        );
      }(),
      'apply' => service.apply(
        service.world(file, input),
        sessionReference: sessionReference,
        persist: persist,
        sourceFile: file,
      ),
      'capture' => () {
        if (file != null || input != null) {
          throw const FormatException(
            'dev world capture takes no world input.',
          );
        }
        if (!persist) {
          throw const FormatException(
            'dev world capture does not accept --transient.',
          );
        }
        return service.capture(
          sessionReference: sessionReference,
          name: name,
          out: out,
          excludedHosts: excludedHosts,
          includeBinary: includeBinary,
          includeAssets: includeAssets,
        );
      }(),
      'status' => () {
        if (file != null || input != null) {
          throw const FormatException('dev world status takes no world input.');
        }
        if (!persist) {
          throw const FormatException(
            'dev world status does not accept --transient.',
          );
        }
        return service.status(sessionReference: sessionReference);
      }(),
      null => () {
        if (file != null || input != null) {
          return service.apply(
            service.world(file, input),
            sessionReference: sessionReference,
            persist: persist,
            sourceFile: file,
          );
        }
        if (!persist) {
          throw const FormatException(
            'dev world --transient requires apply or clear.',
          );
        }
        return service.status(sessionReference: sessionReference);
      }(),
      _ => throw const FormatException(
        'dev world accepts only `apply`, `clear`, `status`, or `capture`.',
      ),
    };
  },
);

int _integer(String value) {
  final parsed = int.tryParse(value);
  if (parsed == null) throw FormatException('Invalid integer: $value');
  return parsed;
}

extension<T> on List<T> {
  T? get firstOrNull => isEmpty ? null : first;
}

/// Resolves the `dev start` auth selection.
///
/// Returns the operator's token for `--auth`, an explicitly disabled state
/// for `--no-auth`, and null when neither flag was passed so the active
/// session's selection is inherited.
({bool enabled, String token})? _readDevStartAuthSelection(
  ArgResults arguments,
) {
  final usedAuth = arguments.wasParsed('auth');
  final usedNoAuth = arguments.wasParsed('no-auth');
  if (usedAuth && usedNoAuth) {
    throw const FormatException(
      'Pass either --auth <token> or --no-auth, not both.',
    );
  }
  if (usedNoAuth) return (enabled: false, token: '');
  if (!usedAuth) return null;
  final token = arguments.option('auth')?.trim() ?? '';
  if (token.isEmpty) {
    throw const FormatException(
      '--auth needs the authentication token to require, for example '
      '--auth my-session-token. Use --no-auth to disable authentication.',
    );
  }
  if (token.length > 256) {
    throw const FormatException('--auth tokens are limited to 256 bytes.');
  }
  return (enabled: true, token: token);
}
