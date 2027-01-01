import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:args/args.dart';
import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:crypto/crypto.dart';
import 'package:lon/lon.dart';
import 'package:path/path.dart' as p;
import 'package:yaml_edit/yaml_edit.dart';

import '../application/cockpit_compact_json.dart';

part 'output/concise_schema.dart';
part 'output/dev_projectors.dart';
part 'output/operation_projectors.dart';
part 'output/resource_projectors.dart';

enum CockpitCliFormat { lon, json, yaml, jsonl, path, none }

enum CockpitCliOutputView { brief, more, full }

void cockpitAddCliOutputOptions(ArgParser parser) {
  parser
    ..addOption(
      'format',
      allowed: CockpitCliFormat.values.map((value) => value.name),
      defaultsTo: CockpitCliFormat.lon.name,
      help:
          'Output encoding: lon by default; json only for jq or a JSON-only '
          'consumer; yaml/jsonl for an explicit compatible consumer; path '
          'prints the primary artifact or --output path; none stays silent.',
    )
    ..addOption(
      'view',
      allowed: CockpitCliOutputView.values.map((value) => value.name),
      defaultsTo: CockpitCliOutputView.brief.name,
      help:
          'Response view: brief for the next decision, more for diagnosis, '
          'full for the complete response.',
    )
    ..addOption(
      'output',
      help:
          'Atomically write the selected LON/JSON/YAML/JSONL projection. Stdout '
          'prints only the verified output path; none stays silent. Use '
          '--view full for the complete response.',
    );
}

final class CockpitCliOutputSelection {
  const CockpitCliOutputSelection({
    this.format = CockpitCliFormat.lon,
    this.view = CockpitCliOutputView.brief,
    this.outputPath,
  });

  factory CockpitCliOutputSelection.fromArguments(ArgResults arguments) {
    return CockpitCliOutputSelection(
      format: CockpitCliFormat.values.byName(arguments.option('format')!),
      view: CockpitCliOutputView.values.byName(arguments.option('view')!),
      outputPath: arguments.option('output'),
    );
  }

  factory CockpitCliOutputSelection.fromRawArguments(List<String> arguments) {
    CockpitCliFormat format = CockpitCliFormat.lon;
    CockpitCliOutputView view = CockpitCliOutputView.brief;
    String? optionValue(String name, int index) {
      final argument = arguments[index];
      final prefix = '--$name=';
      if (argument.startsWith(prefix)) return argument.substring(prefix.length);
      if (argument == '--$name' && index + 1 < arguments.length) {
        return arguments[index + 1];
      }
      return null;
    }

    for (var index = 0; index < arguments.length; index += 1) {
      final formatValue = optionValue('format', index);
      if (formatValue != null) {
        format =
            CockpitCliFormat.values
                .where((value) => value.name == formatValue)
                .firstOrNull ??
            format;
      }
      final viewValue = optionValue('view', index);
      if (viewValue != null) {
        view =
            CockpitCliOutputView.values
                .where((value) => value.name == viewValue)
                .firstOrNull ??
            view;
      }
    }
    return CockpitCliOutputSelection(format: format, view: view);
  }

  final CockpitCliFormat format;
  final CockpitCliOutputView view;
  final String? outputPath;
}

final class CockpitCliOutputRenderer {
  const CockpitCliOutputRenderer({
    this.briefMaximumBytes = 2 * 1024,
    this.moreMaximumBytes = 6 * 1024,
    this.inspectBriefMaximumBytes = 6 * 1024,
    this.inspectMoreMaximumBytes = 16 * 1024,
    this.presenter = const CockpitCliAiPresenter(),
  }) : assert(briefMaximumBytes > 0),
       assert(moreMaximumBytes > 0),
       assert(inspectBriefMaximumBytes > 0),
       assert(inspectMoreMaximumBytes > 0);

  final int briefMaximumBytes;
  final int moreMaximumBytes;

  /// Inspect carries the mounted operation map: every visible control plus
  /// offscreen and covered context rows. A general-purpose brief budget would
  /// shrink that map to a handful of rows, so inspect owns a wider budget.
  final int inspectBriefMaximumBytes;
  final int inspectMoreMaximumBytes;
  final CockpitCliAiPresenter presenter;

  String renderJson({
    required String command,
    required Object? data,
    required CockpitCliOutputView view,
  }) => _renderEncoded(
    command: command,
    data: data,
    view: view,
    encode: cockpitCompactJsonText,
  );

  String renderYaml({
    required String command,
    required Object? data,
    required CockpitCliOutputView view,
  }) => _renderEncoded(
    command: command,
    data: data,
    view: view,
    encode: _encodeYaml,
  );

  String renderAi({
    required String command,
    required Object? data,
    required CockpitCliOutputView view,
  }) => _renderEncoded(
    command: command,
    data: data,
    view: view,
    encode: lon.encode,
  );

  String _encodeYaml(Object? value) {
    final editor = YamlEditor('');
    editor.update(const <Object?>[], value);
    return editor.toString();
  }

  String _renderEncoded({
    required String command,
    required Object? data,
    required CockpitCliOutputView view,
    required String Function(Object? value) encode,
  }) {
    if (view == CockpitCliOutputView.full) {
      return encode(cockpitCompactJsonValue(_conciseCliValue(data)));
    }
    final isTree = command == 'dev.tree';
    final isInspect = command == 'dev.inspect';
    final isAssert = command == 'dev.assert';
    final isRunList = command == 'run.list';
    final maximumBytes = switch (view) {
      CockpitCliOutputView.brief =>
        isInspect ? inspectBriefMaximumBytes : briefMaximumBytes,
      _ => isInspect ? inspectMoreMaximumBytes : moreMaximumBytes,
    };
    final attempts = view == CockpitCliOutputView.brief
        ? isTree
              ? const <_ProjectionLimits>[
                  _ProjectionLimits(8, 12, 384, 5),
                  _ProjectionLimits(6, 10, 256, 5),
                  _ProjectionLimits(4, 8, 160, 4),
                ]
              : isRunList
              ? const <_ProjectionLimits>[
                  _ProjectionLimits(12, 8, 160, 3),
                  _ProjectionLimits(8, 8, 128, 3),
                  _ProjectionLimits(4, 6, 96, 3),
                ]
              : isInspect
              ? const <_ProjectionLimits>[
                  _ProjectionLimits(64, 10, 160, 5),
                  _ProjectionLimits(40, 10, 128, 5),
                  _ProjectionLimits(24, 8, 128, 5),
                  _ProjectionLimits(12, 8, 96, 4),
                ]
              : isAssert
              ? const <_ProjectionLimits>[
                  _ProjectionLimits(16, 10, 256, 5),
                  _ProjectionLimits(8, 10, 160, 5),
                  _ProjectionLimits(4, 8, 128, 4),
                ]
              : const <_ProjectionLimits>[
                  _ProjectionLimits(4, 10, 512, 5),
                  _ProjectionLimits(2, 8, 256, 4),
                  _ProjectionLimits(1, 6, 128, 3),
                ]
        : isTree
        ? const <_ProjectionLimits>[
            _ProjectionLimits(24, 32, 1024, 7),
            _ProjectionLimits(16, 24, 512, 6),
            _ProjectionLimits(8, 16, 256, 5),
            _ProjectionLimits(4, 10, 128, 4),
          ]
        : isInspect
        ? const <_ProjectionLimits>[
            _ProjectionLimits(160, 32, 512, 7),
            _ProjectionLimits(96, 24, 256, 6),
            _ProjectionLimits(64, 16, 160, 5),
            _ProjectionLimits(32, 12, 128, 5),
          ]
        : const <_ProjectionLimits>[
            _ProjectionLimits(16, 32, 1024, 7),
            _ProjectionLimits(8, 24, 512, 6),
            _ProjectionLimits(4, 16, 256, 4),
            _ProjectionLimits(2, 10, 128, 3),
          ];
    for (final limits in attempts) {
      final projection = _Projection(limits);
      final projected = presenter._present(
        command: command,
        data: data,
        projection: projection,
        view: view,
        path: r'$.data',
      );
      final value = cockpitCompactJsonValue(
        _conciseCliValue(
          _withProjectionMetadata(
            _withoutSuccessMarker(projected),
            projection.omitted,
          ),
        ),
      );
      final rendered = encode(value);
      if (utf8.encode(rendered).length <= maximumBytes) return rendered;
    }
    if (command == 'error' && data is Map<Object?, Object?>) {
      final rawError = data['error'];
      if (rawError is Map<Object?, Object?>) {
        final baseError = _compactFailure(
          rawError,
          more: view == CockpitCliOutputView.more,
        );
        final rawMessage = '${baseError['message'] ?? ''}';
        if (baseError['code'] is String) {
          baseError['code'] = cockpitTruncateUtf16Safe(
            baseError['code']! as String,
            64,
          );
        }
        baseError['truncated'] = true;
        var maxMessage = min(rawMessage.length, maximumBytes);
        while (true) {
          baseError['message'] = maxMessage < rawMessage.length
              ? '${cockpitTruncateUtf16Safe(rawMessage, maxMessage)}...'
              : rawMessage;
          final rendered = encode(
            cockpitCompactJsonValue(
              _conciseCliValue(<String, Object?>{'error': baseError}),
            ),
          );
          if (utf8.encode(rendered).length <= maximumBytes || maxMessage == 0) {
            return rendered;
          }
          maxMessage = maxMessage > 16 ? maxMessage ~/ 2 : 0;
        }
      }
    }
    return encode(
      cockpitCompactJsonValue(
        _conciseCliValue(<String, Object?>{
          'command': command,
          'truncated': true,
          'reason': 'outputBudgetExceeded',
          'maximumBytes': maximumBytes,
        }),
      ),
    );
  }

  String renderError({
    required String code,
    required String message,
    required bool retryable,
    String? category,
    String? responsibleLayer,
    Map<String, Object?> details = const <String, Object?>{},
    CockpitCliOutputView view = CockpitCliOutputView.brief,
  }) {
    return renderAi(
      command: 'error',
      data: <String, Object?>{
        'error': <String, Object?>{
          'code': code,
          'message': message,
          'retryable': retryable,
          'category': ?category,
          'responsibleLayer': ?responsibleLayer,
          if (details.isNotEmpty) 'details': details,
        },
      },
      view: view,
    );
  }
}

Object? _withoutSuccessMarker(Object? value) {
  if (value is! Map<Object?, Object?> || value['ok'] != true) return value;
  return <String, Object?>{
    for (final entry in value.entries)
      if (entry.key is String && entry.key != 'ok')
        entry.key! as String: entry.value,
  };
}

Object? _withProjectionMetadata(Object? value, Map<String, int> omitted) {
  if (omitted.isEmpty) return value;
  final skipped = omitted.values.fold<int>(0, (total, count) => total + count);
  return switch (value) {
    Map<Object?, Object?>() => <String, Object?>{
      for (final entry in value.entries)
        if (entry.key is String && entry.key != 'more')
          entry.key! as String: entry.value,
      'more': (value['more'] as int? ?? 0) + skipped,
    },
    List<Object?>() => <String, Object?>{'items': value, 'more': skipped},
    _ => <String, Object?>{'value': value, 'more': skipped},
  };
}

final class CockpitCliOutputWriter {
  CockpitCliOutputWriter({
    StringSink? stdoutSink,
    String? workingDirectory,
    CockpitCliOutputRenderer renderer = const CockpitCliOutputRenderer(),
  }) : stdoutSink = stdoutSink ?? stdout,
       workingDirectory = workingDirectory ?? Directory.current.path,
       _renderer = renderer;

  final StringSink stdoutSink;
  final String workingDirectory;
  final CockpitCliOutputRenderer _renderer;

  Future<void> writeSuccess({
    required String command,
    required Object? data,
    required CockpitCliOutputSelection selection,
  }) async {
    _rejectInlineArtifactContent(data);
    CockpitCliFileReceipt? receipt;
    if (selection.outputPath case final path?) {
      final encoded = _encode(
        command: command,
        data: data,
        format: selection.format,
        view: selection.view,
        forFile: true,
      );
      receipt = await _writeFile(
        path,
        '${encoded.text}\n',
        mediaType: encoded.mediaType,
      );
    }
    if (receipt != null) {
      writeReceipt(
        receipt: receipt,
        selection: CockpitCliOutputSelection(
          format: selection.format,
          view: CockpitCliOutputView.brief,
        ),
      );
      return;
    }
    if (selection.format == CockpitCliFormat.path) {
      final primaryPath = _primaryArtifactPath(command, data);
      if (primaryPath == null) {
        throw const FormatException(
          '--format path requires a command artifact or --output.',
        );
      }
      final file = File(primaryPath);
      if (!p.isAbsolute(primaryPath) || !await file.exists()) {
        throw const FormatException(
          'The command artifact path is not an existing absolute file.',
        );
      }
      stdoutSink.writeln(p.normalize(await file.resolveSymbolicLinks()));
      return;
    }
    switch (selection.format) {
      case CockpitCliFormat.none:
        return;
      case CockpitCliFormat.path:
        throw StateError('Path output was not resolved.');
      case CockpitCliFormat.json || CockpitCliFormat.jsonl:
        stdoutSink.writeln(
          _renderer.renderJson(
            command: command,
            data: data,
            view: selection.view,
          ),
        );
      case CockpitCliFormat.yaml:
        stdoutSink.writeln(
          _renderer.renderYaml(
            command: command,
            data: data,
            view: selection.view,
          ),
        );
      case CockpitCliFormat.lon:
        stdoutSink.writeln(
          _renderer.renderAi(
            command: command,
            data: data,
            view: selection.view,
          ),
        );
    }
  }

  void writeJsonLine({
    required String command,
    required Object? data,
    required CockpitCliOutputSelection selection,
  }) {
    if (selection.format != CockpitCliFormat.jsonl ||
        selection.outputPath != null) {
      throw StateError('Streaming JSONL requires stdout JSONL output.');
    }
    _rejectInlineArtifactContent(data);
    stdoutSink.writeln(
      _renderer.renderJson(command: command, data: data, view: selection.view),
    );
  }

  void writeError({
    required String code,
    required String message,
    required bool retryable,
    String? category,
    String? responsibleLayer,
    Map<String, Object?> details = const <String, Object?>{},
    required CockpitCliOutputSelection selection,
    required StringSink stderrSink,
  }) {
    final value = <String, Object?>{
      'error': <String, Object?>{
        'code': code,
        'message': message,
        'retryable': retryable,
        'category': ?category,
        'responsibleLayer': ?responsibleLayer,
        if (details.isNotEmpty) 'details': details,
      },
    };
    switch (selection.format) {
      case CockpitCliFormat.json || CockpitCliFormat.jsonl:
        stderrSink.writeln(
          _renderer.renderJson(
            command: 'error',
            data: value,
            view: selection.view,
          ),
        );
      case CockpitCliFormat.yaml:
        stderrSink.writeln(
          _renderer.renderYaml(
            command: 'error',
            data: value,
            view: selection.view,
          ),
        );
      case CockpitCliFormat.lon ||
          CockpitCliFormat.path ||
          CockpitCliFormat.none:
        stderrSink.writeln(
          _renderer.renderError(
            code: code,
            message: message,
            retryable: retryable,
            category: category,
            responsibleLayer: responsibleLayer,
            details: details,
            view: selection.view,
          ),
        );
    }
  }

  void writeReceipt({
    required CockpitCliFileReceipt receipt,
    required CockpitCliOutputSelection selection,
  }) {
    switch (selection.format) {
      case CockpitCliFormat.none:
        return;
      case CockpitCliFormat.path:
        stdoutSink.writeln(receipt.path);
      case CockpitCliFormat.json || CockpitCliFormat.jsonl:
        stdoutSink.writeln(
          _renderer.renderJson(
            command: 'output.receipt',
            data: receipt.toJson(),
            view: selection.view,
          ),
        );
      case CockpitCliFormat.yaml:
        stdoutSink.writeln(
          _renderer.renderYaml(
            command: 'output.receipt',
            data: receipt.toJson(),
            view: selection.view,
          ),
        );
      case CockpitCliFormat.lon:
        stdoutSink.writeln(receipt.render());
    }
  }

  Future<CockpitCliFileReceipt> _writeFile(
    String requested,
    String text, {
    required String mediaType,
  }) async {
    final resolved = p.normalize(
      p.isAbsolute(requested) ? requested : p.join(workingDirectory, requested),
    );
    final destination = File(resolved);
    await destination.parent.create(recursive: true);
    final token =
        '${pid}_${DateTime.now().microsecondsSinceEpoch}_'
        '${Random.secure().nextInt(1 << 32)}';
    final temporary = File(
      p.join(destination.parent.path, '.${p.basename(resolved)}.$token.tmp'),
    );
    RandomAccessFile? handle;
    try {
      final bytes = utf8.encode(text);
      await temporary.create(exclusive: true);
      handle = await temporary.open(mode: FileMode.write);
      await handle.writeFrom(bytes);
      await handle.flush();
      await handle.close();
      handle = null;
      await temporary.rename(destination.path);
      if (await destination.length() != bytes.length) {
        throw FileSystemException(
          'Output size changed after atomic replacement.',
          destination.path,
        );
      }
      await destination.resolveSymbolicLinks();
      return CockpitCliFileReceipt(
        path: destination.path,
        mediaType: mediaType,
        sizeBytes: bytes.length,
        sha256: sha256.convert(bytes).toString(),
      );
    } finally {
      await handle?.close();
      if (await temporary.exists()) await temporary.delete();
    }
  }

  _CockpitEncodedOutput _encode({
    required String command,
    required Object? data,
    required CockpitCliFormat format,
    required CockpitCliOutputView view,
    required bool forFile,
  }) {
    return switch (format) {
      CockpitCliFormat.lon => _CockpitEncodedOutput(
        text: _renderer.renderAi(command: command, data: data, view: view),
        mediaType: 'application/vnd.lon+text',
      ),
      CockpitCliFormat.json => _CockpitEncodedOutput(
        text: _renderer.renderJson(command: command, data: data, view: view),
        mediaType: 'application/json',
      ),
      CockpitCliFormat.jsonl => _CockpitEncodedOutput(
        text: _renderer.renderJson(command: command, data: data, view: view),
        mediaType: 'application/x-ndjson',
      ),
      CockpitCliFormat.yaml => _CockpitEncodedOutput(
        text: _renderer.renderYaml(command: command, data: data, view: view),
        mediaType: 'application/yaml',
      ),
      CockpitCliFormat.path ||
      CockpitCliFormat.none when forFile => _CockpitEncodedOutput(
        text: _renderer.renderJson(command: command, data: data, view: view),
        mediaType: 'application/json',
      ),
      CockpitCliFormat.path || CockpitCliFormat.none => throw StateError(
        'Path-only output requires a destination file.',
      ),
    };
  }
}

final class _CockpitEncodedOutput {
  const _CockpitEncodedOutput({required this.text, required this.mediaType});

  final String text;
  final String mediaType;
}

String? _primaryArtifactPath(String command, Object? data) {
  if (data is! Map<Object?, Object?>) return null;
  if (command == 'op.run') {
    final output = data['output'];
    if (output is Map<Object?, Object?>) {
      final path = output['path'];
      if (path is String && path.isNotEmpty) return path;
    }
  }
  final evidence = data['evidence'];
  if (evidence is! Map<Object?, Object?>) return null;
  if (command == 'dev.network') {
    final paths = evidence.values
        .whereType<String>()
        .where((path) => path.isNotEmpty)
        .toList(growable: false);
    return paths.length == 1 ? paths.single : null;
  }
  if (command == 'dev.tree') {
    final path = evidence['tree'];
    return path is String && path.isNotEmpty ? path : null;
  }
  if (command != 'dev.screenshot') return null;
  final actual = evidence['actual'];
  if (actual is! Map<Object?, Object?>) return null;
  final path = actual['path'];
  return path is String && path.isNotEmpty ? path : null;
}

void _rejectInlineArtifactContent(Object? value, {String path = r'$'}) {
  if (value is Uint8List || value is ByteData) {
    throw FormatException(
      'Artifact bytes are forbidden in CLI output at $path.',
    );
  }
  if (value case final Map<Object?, Object?> map) {
    for (final entry in map.entries) {
      final key = '${entry.key}';
      final entryValue = entry.value;
      final normalized = key
          .replaceAll(RegExp('[^a-zA-Z0-9]'), '')
          .toLowerCase();
      if (_isInlineArtifactPayloadValue(entryValue) &&
          _isInlineArtifactKey(normalized)) {
        throw FormatException(
          'Artifact or file content is forbidden in CLI output at $path.$key.',
        );
      }
      _rejectInlineArtifactContent(entryValue, path: '$path.$key');
    }
    return;
  }
  if (value case final Iterable<Object?> items) {
    var index = 0;
    for (final item in items) {
      _rejectInlineArtifactContent(item, path: '$path[$index]');
      index += 1;
    }
    return;
  }
  if (value case final String text when _dataUriPattern.hasMatch(text)) {
    throw FormatException('Data URIs are forbidden in CLI output at $path.');
  }
}

bool _isInlineArtifactPayloadValue(Object? value) =>
    value != null && value is! bool && value is! num;

bool _isInlineArtifactKey(String normalized) => _inlineArtifactKeys.any(
  (key) => normalized.endsWith(key) || normalized.endsWith('${key}s'),
);

const Set<String> _inlineArtifactKeys = <String>{
  'artifactpayload',
  'archivebytes',
  'base64',
  'filecontent',
  'imagebytes',
  'payloadbytes',
  'recordingbytes',
  'screenshotbytes',
};

final RegExp _dataUriPattern = RegExp(
  r'^data:[^;,]{1,127}(?:;[^,]{0,127})?;base64,',
  caseSensitive: false,
);

final class CockpitCliFileReceipt {
  const CockpitCliFileReceipt({
    required this.path,
    required this.mediaType,
    required this.sizeBytes,
    required this.sha256,
  });

  final String path;
  final String mediaType;
  final int sizeBytes;
  final String sha256;

  Map<String, Object?> toJson() => <String, Object?>{'path': path};

  String render() => lon.encode(toJson());
}

final class _ProjectionLimits {
  const _ProjectionLimits(
    this.maximumListItems,
    this.maximumMapKeys,
    this.maximumStringLength,
    this.maximumDepth,
  );

  final int maximumListItems;
  final int maximumMapKeys;
  final int maximumStringLength;
  final int maximumDepth;
}

/// Truncates [text] to at most [maxCodeUnits] UTF-16 code units without
/// splitting a surrogate pair.
String cockpitTruncateUtf16Safe(String text, int maxCodeUnits) {
  if (maxCodeUnits <= 0) return '';
  if (text.length <= maxCodeUnits) return text;
  var end = maxCodeUnits;
  final last = text.codeUnitAt(end - 1);
  if (last >= 0xD800 && last <= 0xDBFF) {
    end -= 1;
  }
  return text.substring(0, end);
}

final class _Projection {
  _Projection(this.limits);

  final _ProjectionLimits limits;
  final Map<String, int> omitted = <String, int>{};

  Object? value(Object? source, String path, {int depth = 0}) {
    if (source is String) {
      if (source.length <= limits.maximumStringLength) return source;
      final truncated = cockpitTruncateUtf16Safe(
        source,
        limits.maximumStringLength,
      );
      omitted[path] = source.length - truncated.length;
      return '$truncated...';
    }
    if (source is List<Object?>) {
      if (depth >= limits.maximumDepth) {
        omitted[path] = source.length;
        return const <Object?>[];
      }
      final count = min(source.length, limits.maximumListItems);
      if (count < source.length) omitted[path] = source.length - count;
      return <Object?>[
        for (var index = 0; index < count; index += 1)
          value(source[index], '$path[$index]', depth: depth + 1),
      ];
    }
    if (source is Map<Object?, Object?>) {
      if (depth >= limits.maximumDepth) {
        omitted[path] = source.length;
        return const <String, Object?>{};
      }
      final entries = source.entries
          .where((entry) => entry.key is String && entry.value != null)
          .toList(growable: false);
      final indexed = entries.indexed.toList(growable: false)
        ..sort((left, right) {
          final leftKey = left.$2.key! as String;
          final rightKey = right.$2.key! as String;
          final rank = _priority(leftKey).compareTo(_priority(rightKey));
          return rank != 0 ? rank : left.$1.compareTo(right.$1);
        });
      final count = min(entries.length, limits.maximumMapKeys);
      if (count < entries.length) omitted[path] = entries.length - count;
      final result = <String, Object?>{};
      for (final indexedEntry in indexed.take(count)) {
        final entry = indexedEntry.$2;
        final key = entry.key! as String;
        result[key] = value(entry.value, '$path.$key', depth: depth + 1);
      }
      return result;
    }
    return source;
  }
}

final class CockpitCliAiPresenter {
  const CockpitCliAiPresenter();

  Object? _present({
    required String command,
    required Object? data,
    required _Projection projection,
    required CockpitCliOutputView view,
    required String path,
  }) {
    if (command == 'error' && data is Map<Object?, Object?>) {
      return projection.value(
        _compactErrorEnvelope(data, more: view == CockpitCliOutputView.more),
        path,
      );
    }
    if (command.startsWith('dev.') && data is Map<Object?, Object?>) {
      return projection.value(
        _compactDevEnvelope(data, more: view == CockpitCliOutputView.more),
        path,
      );
    }
    if (command == 'root.add' && data is Map<Object?, Object?>) {
      return projection.value(_compactRoot(data), path);
    }
    if (command == 'root.list' && data is List<Object?>) {
      return projection.value(<String, Object?>{
        'items': data
            .whereType<Map<Object?, Object?>>()
            .map(_compactRoot)
            .toList(growable: false),
        'totalCount': data.length,
      }, path);
    }
    if (const <String>{
          'workspace.register',
          'workspace.rebind',
        }.contains(command) &&
        data is Map<Object?, Object?>) {
      return projection.value(_compactWorkspace(data), path);
    }
    if (command == 'workspace.list' && data is List<Object?>) {
      return projection.value(<String, Object?>{
        'items': data
            .whereType<Map<Object?, Object?>>()
            .map(_compactWorkspace)
            .toList(growable: false),
        'totalCount': data.length,
      }, path);
    }
    if (command == 'op.list' && data is List<Object?>) {
      if (data.length == 1 && data.single is Map<Object?, Object?>) {
        return projection.value(
          _pick(
            data.single! as Map<Object?, Object?>,
            view == CockpitCliOutputView.more
                ? const <String>[
                    'kind',
                    'title',
                    'description',
                    'scope',
                    'mutationClass',
                    'idempotency',
                    'executionMode',
                    'defaultTimeoutMs',
                    'maximumTimeoutMs',
                    'safetyEffects',
                    'requestSchemaRef',
                    'responseSchemaRef',
                  ]
                : const <String>[
                    'kind',
                    'scope',
                    'mutationClass',
                    'idempotency',
                    'executionMode',
                    'defaultTimeoutMs',
                    'maximumTimeoutMs',
                    'safetyEffects',
                  ],
          ),
          path,
        );
      }
      if (data.isEmpty) {
        return const <String, Object?>{
          'operationCount': 0,
          'items': <Object?>[],
        };
      }
      final kinds =
          data
              .whereType<Map<Object?, Object?>>()
              .map((operation) => operation['kind'])
              .whereType<String>()
              .toList(growable: false)
            ..sort();
      if (view == CockpitCliOutputView.more) {
        return projection.value(<String, Object?>{
          'operationCount': data.length,
          'items': <Map<String, Object?>>[
            for (final operation in data.whereType<Map<Object?, Object?>>())
              _pick(operation, const <String>[
                'kind',
                'scope',
                'mutationClass',
                'executionMode',
                'defaultTimeoutMs',
                'maximumTimeoutMs',
              ]),
          ],
        }, path);
      }
      return <String, Object?>{
        'operationCount': data.length,
        'kinds': kinds.join(','),
      };
    }
    if (command == 'explain' && data is Map<Object?, Object?>) {
      return projection.value(
        _compactExplain(data, more: view == CockpitCliOutputView.more),
        path,
      );
    }
    if (command == 'daemon.logs' && data is Map<Object?, Object?>) {
      final lines = data['lines'];
      if (lines is List<Object?>) {
        final start = max(0, lines.length - projection.limits.maximumListItems);
        return projection.value(<String, Object?>{
          ...Map<String, Object?>.from(data),
          if (start > 0) 'omittedLineCount': start,
          'order': 'newestFirst',
          'lines': lines
              .skip(start)
              .map(_compactDaemonLogLine)
              .toList(growable: false)
              .reversed
              .toList(growable: false),
        }, path);
      }
    }
    if (command == 'op.run' && data is Map<Object?, Object?>) {
      return projection.value(
        _compactOperationResult(data, more: view == CockpitCliOutputView.more),
        path,
      );
    }
    if (const <String>{
          'target.discover',
          'target.register',
          'target.launch',
        }.contains(command) &&
        data is Map<Object?, Object?>) {
      return projection.value(
        _compactTaskOperationResult(
          data,
          more: view == CockpitCliOutputView.more,
        ),
        path,
      );
    }
    if (command == 'session.show' && data is Map<Object?, Object?>) {
      return projection.value(
        _compactSession(data, more: view == CockpitCliOutputView.more),
        path,
      );
    }
    if (data is Map<Object?, Object?> &&
        const <String>{
          'daemon.start',
          'daemon.status',
          'daemon.restart',
        }.contains(command)) {
      final running = data['running'] == true;
      final healthy = data['healthy'] == true;
      return projection.value(<String, Object?>{
        'state': !running
            ? 'stopped'
            : healthy
            ? 'ready'
            : 'degraded',
        ..._pick(
          data,
          view == CockpitCliOutputView.brief
              ? const <String>['auth', 'diagnostic']
              : const <String>[
                  'auth',
                  'processId',
                  'endpoint',
                  'engineVersion',
                  'apiVersion',
                  'startedAt',
                  'diagnostic',
                ],
        ),
      }, path);
    }
    if (data is Map<Object?, Object?> && command == 'target.inspect') {
      final output = data['output'];
      final inspection = output is Map<Object?, Object?> ? output : data;
      return projection.value(<String, Object?>{
        ..._compactTargetInspection(
          inspection,
          more: view == CockpitCliOutputView.more,
        ),
        if (data['outcome'] != null && data['outcome'] != 'succeeded')
          'outcome': data['outcome'],
        if (data['failure'] is Map<Object?, Object?>)
          'failure': _compactFailure(
            data['failure']! as Map<Object?, Object?>,
            more: view == CockpitCliOutputView.more,
          ),
      }, path);
    }
    if (data is Map<Object?, Object?> && command == 'run.get') {
      return projection.value(
        _compactRun(data, more: view == CockpitCliOutputView.more),
        path,
      );
    }
    if (data is Map<Object?, Object?> &&
        command == 'run.list' &&
        data['items'] is List<Object?>) {
      return projection.value(
        _compactRunList(data, more: view == CockpitCliOutputView.more),
        path,
      );
    }
    if (data is Map<Object?, Object?> &&
        command == 'run.events' &&
        data['items'] is List<Object?>) {
      return projection.value(
        _compactRunEvents(data, more: view == CockpitCliOutputView.more),
        path,
      );
    }
    if (data is Map<Object?, Object?> && command == 'run.events') {
      return projection.value(
        _compactRunStreamItem(data, more: view == CockpitCliOutputView.more),
        path,
      );
    }
    if (data is Map<Object?, Object?> &&
        (command == 'case.run' || command == 'suite.run')) {
      return projection.value(
        _pick(data, const <String>['runId', 'replayed']),
        path,
      );
    }
    if (data is Map<Object?, Object?> && data['items'] is List<Object?>) {
      final compacted = _compactCollection(command, data, view);
      if (compacted != null) return projection.value(compacted, path);
    }
    if (data is List<Object?>) {
      final compacted = _compactCollection(command, <String, Object?>{
        'totalCount': data.length,
        'items': data,
      }, view);
      if (compacted != null) return projection.value(compacted, path);
    }
    if ((command == 'case.validate' || command == 'suite.validate') &&
        data is Map<Object?, Object?>) {
      return projection.value(
        _compactValidationResult(data, more: view == CockpitCliOutputView.more),
        path,
      );
    }
    if (command == 'suite.report' && data is Map<Object?, Object?>) {
      final report = Map<String, Object?>.from(data);
      final rawCases = report['cases'];
      if (rawCases is List<Object?>) {
        final ordered = rawCases.indexed.toList(growable: false)
          ..sort((left, right) {
            final rank = _caseRank(left.$2).compareTo(_caseRank(right.$2));
            return rank != 0 ? rank : left.$1.compareTo(right.$1);
          });
        report['cases'] = <Object?>[
          for (final item in ordered) _compactReportCase(item.$2),
        ];
      }
      return projection.value(report, path);
    }
    return projection.value(data, path);
  }
}

Map<String, Object?> _pick(
  Map<Object?, Object?> source,
  Iterable<String> keys,
) => <String, Object?>{
  for (final key in keys)
    if (source[key] != null) key: source[key],
};
