import 'dart:convert';
import 'dart:io';

import '../infrastructure/cockpit_file_system.dart';

typedef CockpitCrashCommandRunner =
    Future<ProcessResult> Function(String executable, List<String> arguments);

final class CockpitCrashEvidenceSummary {
  const CockpitCrashEvidenceSummary({
    required this.source,
    required this.kind,
    required this.summary,
    this.exitCode,
    this.path,
    this.timestamp,
  });

  final String source;
  final String kind;
  final String summary;
  final int? exitCode;
  final String? path;
  final DateTime? timestamp;

  Map<String, Object?> toJson() => <String, Object?>{
    'source': source,
    'kind': kind,
    'summary': summary,
    if (exitCode != null) 'exitCode': exitCode,
    if (path != null) 'path': path,
    if (timestamp != null) 'timestamp': timestamp!.toUtc().toIso8601String(),
  };
}

final class CockpitCrashEvidenceCollector {
  const CockpitCrashEvidenceCollector({
    CockpitFileSystem fileSystem = const LocalCockpitFileSystem(),
    CockpitCrashCommandRunner? runCommand,
    this.maxExcerptBytes = 4096,
    this.maxEntries = 10,
  }) : _fileSystem = fileSystem,
       _runCommand = runCommand ?? _defaultRunCommand;

  final CockpitFileSystem _fileSystem;
  final CockpitCrashCommandRunner _runCommand;
  final int maxExcerptBytes;
  final int maxEntries;

  CockpitCrashEvidenceSummary? collectProcessCrash({
    required int exitCode,
    required String processName,
    String? stderrOutput,
    DateTime? timestamp,
  }) {
    if (exitCode == 0) return null;
    final signal = _signalName(exitCode);
    final header = signal == null
        ? '$processName exited with code $exitCode'
        : '$processName terminated by $signal (exitCode $exitCode)';
    final excerpt = _boundedTail(stderrOutput ?? '', maxExcerptBytes);
    final summary = excerpt.isEmpty ? header : '$header\n$excerpt';
    return CockpitCrashEvidenceSummary(
      source: 'process',
      kind: signal == null ? 'processExit' : 'processCrash',
      summary: summary,
      exitCode: exitCode,
      timestamp: (timestamp ?? DateTime.now()).toUtc(),
    );
  }

  Future<List<CockpitCrashEvidenceSummary>> collectPlatformCrashSummaries({
    required String platform,
    String? appIdentifier,
    String? deviceId,
    DateTime? since,
    List<String> searchDirectories = const <String>[],
  }) async {
    final normalized = platform.trim().toLowerCase();
    return switch (normalized) {
      'macos' || 'ios' => _collectAppleCrashReports(
        platform: normalized,
        appIdentifier: appIdentifier,
        since: since,
        searchDirectories: searchDirectories,
      ),
      'android' => _collectAndroidDropboxSummaries(
        appIdentifier: appIdentifier,
        deviceId: deviceId,
      ),
      _ => const <CockpitCrashEvidenceSummary>[],
    };
  }

  Future<List<CockpitCrashEvidenceSummary>> _collectAppleCrashReports({
    required String platform,
    String? appIdentifier,
    DateTime? since,
    required List<String> searchDirectories,
  }) async {
    final directories = searchDirectories.isNotEmpty
        ? searchDirectories
        : _defaultAppleCrashDirectories();
    final filter = appIdentifier?.trim().toLowerCase();
    final summaries = <CockpitCrashEvidenceSummary>[];
    final candidates = <({FileSystemEntity entity, DateTime modified})>[];

    for (final dirPath in directories) {
      try {
        final dir = _fileSystem.directory(dirPath);
        if (!await dir.exists()) continue;
        await for (final entity in dir.list(followLinks: false)) {
          final lowerName = _fileSystem.pathContext
              .basename(entity.path)
              .toLowerCase();
          if (!lowerName.endsWith('.ips') && !lowerName.endsWith('.crash')) {
            continue;
          }
          if (filter != null &&
              filter.isNotEmpty &&
              !lowerName.contains(filter)) {
            continue;
          }
          final stat = await entity.stat();
          if (stat.type != FileSystemEntityType.file) continue;
          final modified = stat.modified.toUtc();
          if (since != null && modified.isBefore(since.toUtc())) continue;
          candidates.add((entity: entity, modified: modified));
        }
      } on Object {
        continue;
      }
    }

    candidates.sort((left, right) => right.modified.compareTo(left.modified));
    for (final candidate in candidates.take(maxEntries)) {
      try {
        final raw = await _fileSystem
            .file(candidate.entity.path)
            .readAsString();
        final isIps = candidate.entity.path.toLowerCase().endsWith('.ips');
        final excerpt = isIps
            ? _summarizeIps(raw, maxExcerptBytes)
            : _boundedHead(raw, maxExcerptBytes);
        if (excerpt.isEmpty) continue;
        summaries.add(
          CockpitCrashEvidenceSummary(
            source: platform == 'ios' ? 'ios.ips' : 'macos.diagnosticReports',
            kind: 'nativeCrash',
            summary: excerpt,
            path: candidate.entity.path,
            timestamp: candidate.modified,
          ),
        );
      } on Object {
        continue;
      }
    }
    return List<CockpitCrashEvidenceSummary>.unmodifiable(summaries);
  }

  Future<List<CockpitCrashEvidenceSummary>> _collectAndroidDropboxSummaries({
    String? appIdentifier,
    String? deviceId,
  }) async {
    const tags = <(String tag, String source, String kind)>[
      ('data_app_crash', 'android.dropbox', 'nativeCrash'),
      ('data_app_anr', 'android.anr', 'anr'),
      ('SYSTEM_TOMBSTONE', 'android.tombstone', 'tombstone'),
    ];
    final filter = appIdentifier?.trim().toLowerCase();
    final summaries = <CockpitCrashEvidenceSummary>[];
    for (final entry in tags) {
      if (summaries.length >= maxEntries) break;
      final args = <String>[
        if (deviceId != null && deviceId.isNotEmpty) ...<String>[
          '-s',
          deviceId,
        ],
        'shell',
        'dumpsys',
        'dropbox',
        '--print',
        entry.$1,
      ];
      try {
        final result = await _runCommand('adb', args);
        if (result.exitCode != 0) continue;
        final text = '${result.stdout}'.replaceAll('\x00', '').trim();
        if (text.isEmpty || text.contains('(No entries found)')) continue;
        if (filter != null &&
            filter.isNotEmpty &&
            !text.toLowerCase().contains(filter)) {
          continue;
        }
        summaries.add(
          CockpitCrashEvidenceSummary(
            source: entry.$2,
            kind: entry.$3,
            summary: _boundedTail(text, maxExcerptBytes),
          ),
        );
      } on Object {
        continue;
      }
    }
    return List<CockpitCrashEvidenceSummary>.unmodifiable(summaries);
  }

  List<String> _defaultAppleCrashDirectories() {
    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty) return const <String>[];
    return <String>[
      _fileSystem.pathContext.join(
        home,
        'Library',
        'Logs',
        'DiagnosticReports',
      ),
    ];
  }
}

Future<ProcessResult> _defaultRunCommand(
  String executable,
  List<String> arguments,
) => Process.run(executable, arguments);

String? _signalName(int exitCode) => switch (exitCode) {
  -4 || 132 => 'SIGILL',
  -5 || 133 => 'SIGTRAP',
  -6 || 134 => 'SIGABRT',
  -9 || 137 => 'SIGKILL',
  -10 || 138 => 'SIGBUS',
  -11 || 139 => 'SIGSEGV',
  -15 || 143 => 'SIGTERM',
  _ => null,
};

String _summarizeIps(String raw, int maxBytes) {
  final sanitized = raw.replaceAll('\x00', '').trim();
  if (sanitized.isEmpty) return '';
  final newline = sanitized.indexOf('\n');
  if (newline > 0) {
    final bodyText = sanitized.substring(newline + 1).trim();
    try {
      final body = jsonDecode(bodyText);
      if (body is Map<Object?, Object?>) {
        final parts = <String>[];
        final procName = body['procName'];
        if (procName != null) parts.add('process: $procName');
        final exception = body['exception'];
        if (exception is Map<Object?, Object?>) {
          parts.add(
            'exception: ${exception['type'] ?? ''} ${exception['signal'] ?? ''}'
                .trim(),
          );
        }
        final termination = body['termination'];
        if (termination is Map<Object?, Object?>) {
          parts.add(
            'termination: ${termination['indicator'] ?? termination['namespace'] ?? ''}'
                .trim(),
          );
        }
        final faultingThread = body['faultingThread'];
        if (faultingThread != null) {
          parts.add('faultingThread: $faultingThread');
        }
        if (parts.isNotEmpty) {
          return _boundedHead(parts.join('\n'), maxBytes);
        }
      }
    } on FormatException {
      // Fall back to bounded raw excerpt below.
    }
  }
  return _boundedHead(sanitized, maxBytes);
}

String _boundedHead(String text, int maxBytes) {
  final clean = text.replaceAll('\x00', '').trim();
  if (clean.isEmpty) return '';
  final bytes = utf8.encode(clean);
  if (bytes.length <= maxBytes) return clean;
  final clipped = utf8.decode(bytes.sublist(0, maxBytes), allowMalformed: true);
  return '$clipped\n... [truncated]';
}

String _boundedTail(String text, int maxBytes) {
  final clean = text.replaceAll('\x00', '').trim();
  if (clean.isEmpty) return '';
  final bytes = utf8.encode(clean);
  if (bytes.length <= maxBytes) return clean;
  final clipped = utf8.decode(
    bytes.sublist(bytes.length - maxBytes),
    allowMalformed: true,
  );
  return '[truncated] ...\n$clipped';
}
