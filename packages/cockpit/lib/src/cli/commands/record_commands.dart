import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:path/path.dart' as p;

import '../../application/cockpit_interaction_recording_service.dart';
import '../../foundation/cockpit_world_document.dart';
import '../../test/cockpit_test_document_compiler.dart';
import '../cockpit_cli_runtime.dart';
import '../cockpit_dev_runtime.dart';
import '../cockpit_record_runtime.dart';
import 'dev_command_options.dart';

/// Input handed to an injectable `--verify` replay callback on
/// `cockpit record export`.
final class CockpitRecordVerificationInput {
  const CockpitRecordVerificationInput({
    required this.caseYaml,
    this.casePath,
    this.worldYaml,
    this.worldPath,
    this.world,
  });

  final String caseYaml;
  final String? casePath;
  final String? worldYaml;
  final String? worldPath;
  final CockpitWorld? world;
}

/// Outcome returned by a [CockpitRecordExportVerifier].
final class CockpitRecordVerificationOutcome {
  const CockpitRecordVerificationOutcome({required this.passed, this.message});

  final bool passed;
  final String? message;
}

typedef CockpitRecordExportVerifier =
    Future<CockpitRecordVerificationOutcome> Function(
      CockpitRecordVerificationInput input,
    );

final class CockpitRecordCommand extends Command<int> {
  CockpitRecordCommand(
    this.runtime, {
    CockpitRecordExportVerifier? exportVerifier,
  }) {
    final record = CockpitRecordRuntime(runtime, CockpitDevRuntime(runtime));
    for (final action in const <String>['start', 'pause', 'resume', 'stop']) {
      addSubcommand(_lifecycle(runtime, record, action));
    }
    addSubcommand(_status(runtime, record));
    addSubcommand(_steps(runtime, record));
    addSubcommand(_export(runtime, record, exportVerifier: exportVerifier));
  }

  final CockpitCliRuntime runtime;

  @override
  String get name => 'record';

  @override
  String get description =>
      'Record in-app interactions on the live development app and export them '
      'as a Cockpit case. Targets the development session through the '
      'supervisor by default; pass --endpoint to dial a self-managed app '
      'directly.';
}

void _addRecorderTargetOptions(ArgParser parser) {
  cockpitAddDevSessionOption(parser);
  parser.addOption(
    'endpoint',
    help:
        'Connect directly to this app remote-session base URL instead of the '
        'development session; only for apps launched outside a managed '
        'session.',
  );
}

CockpitLeafCommand _lifecycle(
  CockpitCliRuntime runtime,
  CockpitRecordRuntime record,
  String action,
) => CockpitLeafCommand(
  runtime: runtime,
  name: action,
  description: switch (action) {
    'start' => 'Start recording in-app interactions.',
    'pause' => 'Pause the active interaction recording.',
    'resume' => 'Resume the paused interaction recording.',
    _ => 'Stop the interaction recording and return the recorded result.',
  },
  example: action == 'start'
      ? 'cockpit record start --name checkout'
      : 'cockpit record $action',
  configure: (parser) {
    _addRecorderTargetOptions(parser);
    if (action == 'start') {
      parser
        ..addOption('name', help: 'Recording session name.')
        ..addFlag(
          'capture-world',
          negatable: false,
          help: 'Capture live HTTP traffic alongside recorded interactions.',
        );
    }
  },
  action: (arguments) async {
    final (service, exitCode) = await record.resolve(
      action: 'record.$action',
      session: arguments.option('session'),
      endpoint: arguments.option('endpoint'),
    );
    if (service == null) return exitCode;
    final payload = switch (action) {
      'start' => await service.start(
        name: _optionalName(arguments),
        captureWorld: arguments.flag('capture-world'),
      ),
      'pause' => await service.pause(),
      'resume' => await service.resume(),
      _ => await service.stop(),
    };
    await runtime.success(payload);
    return cockpitSuccessExitCode;
  },
);

CockpitLeafCommand _status(
  CockpitCliRuntime runtime,
  CockpitRecordRuntime record,
) => CockpitLeafCommand(
  runtime: runtime,
  name: 'status',
  description: 'Read the interaction recording session, or idle.',
  example: 'cockpit record status',
  configure: _addRecorderTargetOptions,
  action: (arguments) => _read(
    runtime,
    record,
    arguments,
    action: 'record.status',
    service: (service) => service.status(),
  ),
);

CockpitLeafCommand _steps(
  CockpitCliRuntime runtime,
  CockpitRecordRuntime record,
) => CockpitLeafCommand(
  runtime: runtime,
  name: 'steps',
  description: 'Read the recorded interaction steps after a cursor.',
  example: 'cockpit record steps --after 10',
  configure: (parser) {
    _addRecorderTargetOptions(parser);
    parser.addOption(
      'after',
      defaultsTo: '0',
      help: 'Only return steps recorded after this many consumed steps.',
    );
  },
  action: (arguments) async {
    final after = int.tryParse(arguments.option('after')!);
    if (after == null || after < 0) {
      throw const FormatException('--after must be a non-negative integer.');
    }
    return _read(
      runtime,
      record,
      arguments,
      action: 'record.steps',
      service: (service) => service.steps(after: after),
    );
  },
);

CockpitLeafCommand _export(
  CockpitCliRuntime runtime,
  CockpitRecordRuntime record, {
  CockpitRecordExportVerifier? exportVerifier,
}) => CockpitLeafCommand(
  runtime: runtime,
  name: 'export',
  description: 'Export the recording as case YAML or a complete flow bundle.',
  example:
      'cockpit record export --out flow.case.yaml --capture-world '
      '--generate-assertions --verify',
  configure: (parser) {
    _addRecorderTargetOptions(parser);
    parser
      ..addOption('out', help: 'Write the document to this file.')
      ..addOption(
        'world-out',
        help: 'Write the captured cockpit.world/v1 YAML to this file.',
      )
      ..addOption(
        'output-format',
        allowed: const <String>['yaml', 'json'],
        defaultsTo: 'yaml',
        help: 'Case YAML, or the complete flow bundle as JSON.',
      )
      ..addFlag(
        'capture-world',
        negatable: false,
        help:
            'Capture live HTTP exchanges into a redacted .world.yaml file and '
            'prepend a world step to the exported case.',
      )
      ..addFlag(
        'generate-assertions',
        negatable: false,
        help:
            'Insert deterministic waitFor(route) and assertVisible steps for '
            'observed route changes and settled visible texts.',
      )
      ..addFlag(
        'verify',
        negatable: false,
        help:
            'Compile the exported case and world YAML documents (and invoke '
            'replay verification when configured).',
      );
  },
  action: (arguments) async {
    final (service, exitCode) = await record.resolve(
      action: 'record.export',
      session: arguments.option('session'),
      endpoint: arguments.option('endpoint'),
    );
    if (service == null) return exitCode;
    final format = arguments.option('output-format')!;
    final captureWorld = arguments.flag('capture-world');
    final generateAssertions = arguments.flag('generate-assertions');
    final verify = arguments.flag('verify');
    final out = arguments.option('out');
    final worldOut = arguments.option('world-out');
    final resolvedOut = out == null
        ? null
        : p.normalize(
            p.isAbsolute(out) ? out : p.join(runtime.workingDirectory, out),
          );
    final resolvedWorldOut = !captureWorld
        ? null
        : worldOut != null
        ? p.normalize(
            p.isAbsolute(worldOut)
                ? worldOut
                : p.join(runtime.workingDirectory, worldOut),
          )
        : resolvedOut != null
        ? _defaultWorldOutputPath(resolvedOut)
        : null;
    final relativeWorldPath = resolvedOut != null && resolvedWorldOut != null
        ? p.posix.normalize(
            p
                .relative(resolvedWorldOut, from: p.dirname(resolvedOut))
                .replaceAll('\\', '/'),
          )
        : worldOut != null
        ? p.posix.normalize(worldOut.replaceAll('\\', '/'))
        : null;

    final exported = await service.exportFlow(
      captureWorld: captureWorld,
      generateAssertions: generateAssertions,
      worldPath: relativeWorldPath,
    );
    final bundle = exported.bundle;
    final worldYaml = exported.worldYaml;

    if (resolvedOut != null) {
      final document = format == 'yaml'
          ? bundle.caseYaml
          : const JsonEncoder.withIndent('  ').convert(bundle.toJson());
      final outFile = File(resolvedOut);
      await outFile.parent.create(recursive: true);
      await outFile.writeAsString('$document\n', flush: true);
    }
    if (resolvedWorldOut != null && worldYaml != null) {
      final worldFile = File(resolvedWorldOut);
      await worldFile.parent.create(recursive: true);
      await worldFile.writeAsString(worldYaml, flush: true);
    }

    if (verify) {
      final verificationExit = await _verifyExportedDocuments(
        runtime,
        caseYaml: bundle.caseYaml,
        casePath: resolvedOut,
        worldYaml: worldYaml,
        worldPath: resolvedWorldOut ?? exported.worldPath,
        expectedRelativeWorldPath: exported.worldPath,
        world: exported.world,
        exportVerifier: exportVerifier,
      );
      if (verificationExit != cockpitSuccessExitCode) {
        return verificationExit;
      }
    }

    if (resolvedOut == null) {
      final payload = exported.toDocument(format: format);
      if (verify) payload['verified'] = true;
      await runtime.success(payload);
      return cockpitSuccessExitCode;
    }
    await runtime.success(<String, Object?>{
      'format': format,
      'path': resolvedOut,
      if (resolvedWorldOut != null && worldYaml != null)
        'worldPath': resolvedWorldOut,
      if (exported.generatedAssertionCount > 0)
        'generatedAssertions': exported.generatedAssertionCount,
      if (verify) 'verified': true,
    });
    return cockpitSuccessExitCode;
  },
);

String _defaultWorldOutputPath(String caseOutputPath) {
  final dir = p.dirname(caseOutputPath);
  final base = p.basename(caseOutputPath);
  if (base.endsWith('.case.yaml')) {
    return p.join(
      dir,
      '${base.substring(0, base.length - '.case.yaml'.length)}.world.yaml',
    );
  }
  final stem = p.basenameWithoutExtension(caseOutputPath);
  return p.join(dir, '$stem.world.yaml');
}

Future<int> _verifyExportedDocuments(
  CockpitCliRuntime runtime, {
  required String caseYaml,
  required String? casePath,
  required String? worldYaml,
  required String? worldPath,
  required String? expectedRelativeWorldPath,
  required CockpitWorld? world,
  required CockpitRecordExportVerifier? exportVerifier,
}) async {
  final compiled = const CockpitTestDocumentCompiler().compile(
    caseYaml,
    format: CockpitDocumentFormat.yaml,
  );
  if (!compiled.isSuccess) {
    runtime.error(
      code: 'verificationFailed',
      message: compiled.diagnostics
          .map((diagnostic) => diagnostic.message)
          .join('; '),
    );
    return cockpitDataExitCode;
  }
  final testCase = compiled.requireCase().testCase;

  CockpitWorld? decodedWorld = world;
  if (worldYaml != null) {
    try {
      decodedWorld = cockpitDecodeWorld(
        worldYaml,
        path: worldPath ?? expectedRelativeWorldPath ?? 'world.yaml',
      );
    } on FormatException catch (error) {
      runtime.error(code: 'verificationFailed', message: error.message);
      return cockpitDataExitCode;
    }
    final referencesWorld =
        <CockpitTestStepTemplate>[...testCase.setup, ...testCase.steps].any((
          step,
        ) {
          final op = step.operation;
          return op is CockpitTestWorldOperationTemplate &&
              op.file?.value == expectedRelativeWorldPath;
        });
    if (!referencesWorld) {
      runtime.error(
        code: 'verificationFailed',
        message:
            'Exported case does not reference world file '
            '"$expectedRelativeWorldPath".',
      );
      return cockpitDataExitCode;
    }
  }

  if (exportVerifier != null) {
    final outcome = await exportVerifier(
      CockpitRecordVerificationInput(
        caseYaml: caseYaml,
        casePath: casePath,
        worldYaml: worldYaml,
        worldPath: worldPath,
        world: decodedWorld,
      ),
    );
    if (!outcome.passed) {
      runtime.error(
        code: 'replayVerificationFailed',
        message:
            outcome.message ??
            'Replay verification under exported world failed.',
      );
      return 1;
    }
  }
  return cockpitSuccessExitCode;
}

Future<int> _read(
  CockpitCliRuntime runtime,
  CockpitRecordRuntime record,
  ArgResults arguments, {
  required String action,
  required Future<Map<String, Object?>> Function(
    CockpitInteractionRecordingService service,
  )
  service,
}) async {
  final (resolved, exitCode) = await record.resolve(
    action: action,
    session: arguments.option('session'),
    endpoint: arguments.option('endpoint'),
  );
  if (resolved == null) return exitCode;
  await runtime.success(await service(resolved));
  return cockpitSuccessExitCode;
}

String? _optionalName(ArgResults arguments) {
  final name = arguments.option('name')?.trim();
  return name == null || name.isEmpty ? null : name;
}
