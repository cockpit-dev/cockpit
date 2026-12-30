import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../infrastructure/cockpit_process_manager.dart';
import '../infrastructure/cockpit_process_output_collector.dart';
import 'cockpit_json_rpc_peer.dart';

const int cockpitDefaultWorkerMaxOutputBytes = 4 * 1024 * 1024;

final class CockpitWorkerProcessManager implements CockpitProcessManager {
  CockpitWorkerProcessManager({
    CockpitProcessManager? delegate,
    Map<String, String>? environment,
    this.maxOutputBytes = cockpitDefaultWorkerMaxOutputBytes,
  }) : _delegate = delegate ?? const LocalCockpitProcessManager(),
       _environment = Map<String, String>.unmodifiable(
         cockpitMinimumChildEnvironment(environment: environment),
       );

  final CockpitProcessManager _delegate;
  final Map<String, String> _environment;
  final int maxOutputBytes;
  final Object _scopeKey = Object();

  Future<T> runScoped<T>(
    CockpitRpcCancellation cancellation,
    Future<T> Function() action,
  ) {
    final scope = _WorkerProcessScope(
      cancellation: cancellation,
      processManager: _delegate,
    );
    return runZoned<Future<T>>(() async {
      try {
        cancellation.throwIfCancelled();
        return await action();
      } finally {
        scope.close();
      }
    }, zoneValues: <Object, Object>{_scopeKey: scope});
  }

  @override
  Future<ProcessResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    Encoding? stdoutEncoding,
    Encoding? stderrEncoding,
  }) async {
    final process = await start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
      includeParentEnvironment: includeParentEnvironment,
      runInShell: runInShell,
    );
    final stdoutCollector = CockpitProcessOutputCollector(
      process.stdout,
      maxBytes: maxOutputBytes,
    );
    final stderrCollector = CockpitProcessOutputCollector(
      process.stderr,
      maxBytes: maxOutputBytes,
    );
    final int exitCode;
    try {
      exitCode = await process.exitCode;
    } on Object {
      await Future.wait<void>(<Future<void>>[
        stdoutCollector.cancel(),
        stderrCollector.cancel(),
      ]);
      rethrow;
    }
    final output = await Future.wait<Object>(<Future<Object>>[
      _collectOutput(stdoutCollector, stdoutEncoding),
      _collectOutput(stderrCollector, stderrEncoding),
    ]);
    final scope = Zone.current[_scopeKey] as _WorkerProcessScope?;
    scope?.cancellation.throwIfCancelled();
    return ProcessResult(process.pid, exitCode, output[0], output[1]);
  }

  @override
  Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    ProcessStartMode mode = ProcessStartMode.normal,
  }) async {
    final scope = Zone.current[_scopeKey] as _WorkerProcessScope?;
    scope?.cancellation.throwIfCancelled();
    final process = await _delegate.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: <String, String>{..._environment, ...?environment},
      includeParentEnvironment: false,
      runInShell: runInShell,
      mode: mode,
    );
    scope?.track(process);
    return process;
  }
}

Future<Object> _collectOutput(
  CockpitProcessOutputCollector collector,
  Encoding? encoding,
) async {
  final bytes = await collector.collectBytes();
  if (encoding == null) {
    return bytes;
  }
  if (identical(encoding, utf8)) {
    return utf8.decode(bytes, allowMalformed: true);
  }
  try {
    return encoding.decode(bytes);
  } on FormatException {
    return utf8.decode(bytes, allowMalformed: true);
  }
}

final class _WorkerProcessScope {
  _WorkerProcessScope({
    required this.cancellation,
    required CockpitProcessManager processManager,
  }) : _processManager = processManager {
    unawaited(cancellation.whenCancelled.then((_) => _cancel()));
  }

  final CockpitRpcCancellation cancellation;
  final CockpitProcessManager _processManager;
  final Set<Process> _processes = <Process>{};
  var _closed = false;

  void track(Process process) {
    if (_closed || cancellation.isCancelled) {
      unawaited(_terminate(process));
      return;
    }
    _processes.add(process);
    process.exitCode.whenComplete(() => _processes.remove(process));
  }

  void close() {
    _closed = true;
    _processes.clear();
  }

  Future<void> _cancel() async {
    if (_closed) return;
    final processes = _processes.toList(growable: false);
    await Future.wait<void>(processes.map(_terminate));
  }

  Future<void> _terminate(Process process) async {
    if (process.pid > 1) {
      final processManager = _processManager;
      if (processManager is LocalCockpitProcessManager &&
          processManager.usesHostProcessManager) {
        await cockpitKillLocalProcessDescendants(process.pid);
      }
    }
    process.kill(ProcessSignal.sigkill);
    await process.exitCode.timeout(
      const Duration(milliseconds: 500),
      onTimeout: () => -1,
    );
  }
}
