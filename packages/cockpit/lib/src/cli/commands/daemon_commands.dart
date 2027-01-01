import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';

import '../../supervisor/cockpit_daemon_host.dart';
import '../cockpit_cli_output.dart';
import '../cockpit_cli_runtime.dart';
import 'daemon_policy_commands.dart';

const int _followLogLineLimitChars = 16 * 1024;
const int _followInitialReadLimitBytes = 2 * 1024 * 1024;
const Duration _defaultFollowPollInterval = Duration(milliseconds: 100);

final class CockpitDaemonCommand extends Command<int> {
  CockpitDaemonCommand(
    this.runtime, {
    Future<void> Function()? followStopSignal,
    Duration followPollInterval = _defaultFollowPollInterval,
  }) : _followStopSignal = followStopSignal,
       _followPollInterval = followPollInterval {
    addSubcommand(CockpitDaemonPolicyCommand(runtime));
    addSubcommand(
      CockpitLeafCommand(
        runtime: runtime,
        name: 'start',
        description: 'Start the Cockpit Supervisor daemon.',
        defaultTimeout: const Duration(minutes: 3),
        maximumTimeout: const Duration(minutes: 10),
        configure: (parser) => parser.addFlag(
          'yolo',
          negatable: false,
          help:
              'Require unrestricted authorization; otherwise preserve a running daemon mode.',
        ),
        action: (arguments) async {
          final client = await runtime.client();
          await client.lifecycle.start(
            authorizationMode: arguments.flag('yolo')
                ? CockpitAuthorizationMode.yolo
                : null,
            timeout: runtime.remainingTimeout,
          );
          await runtime.success((await client.lifecycle.status()).toJson());
          return cockpitSuccessExitCode;
        },
      ),
    );
    addSubcommand(
      CockpitLeafCommand(
        runtime: runtime,
        name: 'status',
        description: 'Read Supervisor daemon status.',
        action: (_) async {
          await runtime.success(
            (await (await runtime.client()).lifecycle.status()).toJson(),
          );
          return cockpitSuccessExitCode;
        },
      ),
    );
    addSubcommand(
      CockpitLeafCommand(
        runtime: runtime,
        name: 'stop',
        description: 'Stop the Supervisor daemon.',
        defaultTimeout: const Duration(minutes: 2),
        maximumTimeout: const Duration(minutes: 10),
        configure: (parser) => parser.addOption(
          'mode',
          allowed: CockpitDaemonShutdownMode.values.map((value) => value.name),
          defaultsTo: CockpitDaemonShutdownMode.drain.name,
        ),
        action: (arguments) async {
          final mode = CockpitDaemonShutdownMode.values.byName(
            arguments.option('mode')!,
          );
          await (await runtime.client()).lifecycle.stop(
            mode: mode,
            timeout: runtime.remainingTimeout,
          );
          await runtime.success(<String, Object?>{
            'stopped': true,
            'mode': mode.name,
          });
          return cockpitSuccessExitCode;
        },
      ),
    );
    addSubcommand(
      CockpitLeafCommand(
        runtime: runtime,
        name: 'restart',
        description: 'Restart the Supervisor daemon.',
        defaultTimeout: const Duration(minutes: 5),
        maximumTimeout: const Duration(minutes: 15),
        configure: (parser) => parser.addFlag(
          'yolo',
          negatable: false,
          help: 'Restart this daemon process with unrestricted authorization.',
        ),
        action: (arguments) async {
          final client = await runtime.client();
          await client.lifecycle.restart(
            authorizationMode: arguments.flag('yolo')
                ? CockpitAuthorizationMode.yolo
                : null,
            timeout: runtime.remainingTimeout,
          );
          await runtime.success((await client.lifecycle.status()).toJson());
          return cockpitSuccessExitCode;
        },
      ),
    );
    addSubcommand(
      CockpitLeafCommand(
        runtime: runtime,
        name: 'logs',
        description: 'Read bounded Supervisor daemon logs.',
        actionManagesTimeout: true,
        configure: (parser) => parser
          ..addOption(
            'lines',
            defaultsTo: '50',
            help: 'Maximum number of trailing log lines (1-2000).',
          )
          ..addFlag(
            'follow',
            abbr: 'f',
            negatable: false,
            help: 'Stream new lines appended to daemon.log until stopped.',
          ),
        action: (arguments) async {
          final raw = arguments.option('lines')!;
          final count = int.tryParse(raw);
          if (count == null || count < 1 || count > 2000) {
            throw const FormatException(
              '--lines must be an integer from 1 to 2000.',
            );
          }
          if (!arguments.flag('follow')) {
            return runtime.runTimed(() async {
              await runtime.success(<String, Object?>{
                'lines': await (await runtime.client()).lifecycle.logs(
                  maximumLines: count,
                ),
              });
              return cockpitSuccessExitCode;
            });
          }

          final format = runtime.outputSelection.format;
          final jsonLines = format == CockpitCliFormat.jsonl;
          if (jsonLines && runtime.outputSelection.outputPath != null) {
            throw const FormatException(
              '--output cannot be combined with streaming JSONL; redirect stdout instead.',
            );
          }
          if (format == CockpitCliFormat.json ||
              format == CockpitCliFormat.yaml ||
              format == CockpitCliFormat.path ||
              format == CockpitCliFormat.none ||
              (format == CockpitCliFormat.lon &&
                  arguments.wasParsed('format'))) {
            throw const FormatException(
              '--follow requires --format jsonl or default text output.',
            );
          }

          final client = await runtime.client();
          await _followDaemonLog(
            File(client.lifecycle.paths.daemonLog),
            initialLines: count,
            pollInterval: _followPollInterval,
            stopSignal: _followStopSignal,
            timeout: runtime.timeoutExplicit ? runtime.remainingTimeout : null,
            emit: jsonLines
                ? (line) => runtime.jsonLine(<String, Object?>{'line': line})
                : runtime.stdoutSink.writeln,
          );
          return cockpitSuccessExitCode;
        },
      ),
    );
    addSubcommand(
      CockpitLeafCommand(
        runtime: runtime,
        name: 'doctor',
        description: 'Inspect Supervisor daemon installation health.',
        action: (_) async {
          await runtime.success(
            await (await runtime.client()).lifecycle.doctor(),
          );
          return cockpitSuccessExitCode;
        },
      ),
    );
  }

  final CockpitCliRuntime runtime;
  final Future<void> Function()? _followStopSignal;
  final Duration _followPollInterval;

  @override
  String get name => 'daemon';

  @override
  String get description => 'Manage the Cockpit Supervisor daemon.';
}

Future<void> _followDaemonLog(
  File file, {
  required int initialLines,
  required Duration pollInterval,
  required void Function(String line) emit,
  Future<void> Function()? stopSignal,
  Duration? timeout,
}) async {
  var stopped = false;
  final stopCompleter = Completer<void>();
  final subscriptions = <StreamSubscription<ProcessSignal>>[];
  Timer? timeoutTimer;

  void requestStop() {
    if (!stopped) {
      stopped = true;
      if (!stopCompleter.isCompleted) {
        stopCompleter.complete();
      }
    }
  }

  if (stopSignal != null) {
    unawaited(stopSignal().whenComplete(requestStop));
  } else {
    subscriptions.add(
      ProcessSignal.sigint.watch().listen((_) => requestStop()),
    );
    if (!Platform.isWindows) {
      subscriptions.add(
        ProcessSignal.sigterm.watch().listen((_) => requestStop()),
      );
    }
  }
  if (timeout != null) {
    timeoutTimer = Timer(timeout, requestStop);
  }

  var offset = 0;
  final pendingBytes = <int>[];

  void emitLine(String line) {
    if (line.length <= _followLogLineLimitChars) {
      emit(line);
      return;
    }
    var start = line.length - _followLogLineLimitChars;
    final first = line.codeUnitAt(start);
    if (first >= 0xDC00 && first <= 0xDFFF && start + 1 < line.length) {
      start += 1;
    }
    emit('…[truncated]${line.substring(start)}');
  }

  String decodeLine(List<int> bytes, int start, int end) {
    final trimmedEnd = end > start && bytes[end - 1] == 0x0D ? end - 1 : end;
    return utf8.decode(
      start == 0 && trimmedEnd == bytes.length
          ? bytes
          : bytes.sublist(start, trimmedEnd),
      allowMalformed: true,
    );
  }

  Future<void> readAppended({required bool initial}) async {
    if (!await file.exists()) {
      offset = 0;
      pendingBytes.clear();
      return;
    }
    final handle = await file.open();
    try {
      final length = await handle.length();
      if (initial) {
        if (length > 0) {
          final startOffset = length > _followInitialReadLimitBytes
              ? length - _followInitialReadLimitBytes
              : 0;
          if (startOffset > 0) {
            await handle.setPosition(startOffset);
          }
          final bytes = await handle.read(length - startOffset);
          var scanStart = 0;
          if (startOffset > 0) {
            final firstNewline = bytes.indexOf(0x0A);
            scanStart = firstNewline < 0 ? bytes.length : firstNewline + 1;
          }
          final completeLines = <String>[];
          var lineStart = scanStart;
          for (var i = scanStart; i < bytes.length; i += 1) {
            if (bytes[i] == 0x0A) {
              completeLines.add(decodeLine(bytes, lineStart, i));
              lineStart = i + 1;
            }
          }
          final start = completeLines.length > initialLines
              ? completeLines.length - initialLines
              : 0;
          for (var i = start; i < completeLines.length; i += 1) {
            emitLine(completeLines[i]);
          }
          if (lineStart < bytes.length) {
            pendingBytes.addAll(bytes.sublist(lineStart));
          }
        }
        offset = length;
        return;
      }

      if (length < offset) {
        offset = 0;
        pendingBytes.clear();
      }
      if (length == offset) {
        return;
      }
      await handle.setPosition(offset);
      final chunk = await handle.read(length - offset);
      offset += chunk.length;
      if (chunk.isEmpty) {
        return;
      }
      pendingBytes.addAll(chunk);
      var lineStart = 0;
      for (var i = 0; i < pendingBytes.length; i += 1) {
        if (pendingBytes[i] == 0x0A) {
          emitLine(decodeLine(pendingBytes, lineStart, i));
          lineStart = i + 1;
        }
      }
      if (lineStart > 0) {
        pendingBytes.removeRange(0, lineStart);
      }
    } finally {
      await handle.close();
    }
  }

  try {
    await readAppended(initial: true);
    while (!stopped) {
      await Future.any<void>(<Future<void>>[
        Future<void>.delayed(pollInterval),
        stopCompleter.future,
      ]);
      await readAppended(initial: false);
    }
    if (pendingBytes.isNotEmpty) {
      emitLine(decodeLine(pendingBytes, 0, pendingBytes.length));
      pendingBytes.clear();
    }
  } finally {
    timeoutTimer?.cancel();
    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
  }
}
