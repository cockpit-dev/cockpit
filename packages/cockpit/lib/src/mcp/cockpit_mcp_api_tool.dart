import 'dart:convert';
import 'dart:io';

import '../application/cockpit_application_service_exception.dart';
import '../supervisor/cockpit_supervisor_api_client.dart';
import 'cockpit_mcp_api_resources.dart';
import 'cockpit_mcp_error.dart';
import 'cockpit_mcp_tool.dart';

typedef CockpitMcpApiToolAction =
    Future<Map<String, Object?>> Function(
      CockpitSupervisorApiClient api,
      Map<String, Object?> arguments,
    );

final class CockpitMcpApiTool extends CockpitMcpTool {
  CockpitMcpApiTool({
    required this.client,
    required this.name,
    required this.description,
    required this.inputSchema,
    required CockpitMcpApiToolAction action,
    this.toolAnnotations = CockpitMcpToolAnnotations.defaults,
    this.featureCategories = const <CockpitMcpFeatureCategory>[
      CockpitMcpFeatureCategory.all,
    ],
    this.isEnabledByDefault = true,
  }) : _action = action;

  final CockpitMcpClientProvider client;

  @override
  final String name;

  @override
  final String description;

  @override
  final Map<String, Object?> inputSchema;

  final CockpitMcpApiToolAction _action;
  final CockpitMcpToolAnnotations toolAnnotations;
  final List<CockpitMcpFeatureCategory> featureCategories;
  final bool isEnabledByDefault;

  @override
  CockpitMcpToolAnnotations get annotations => toolAnnotations;

  @override
  List<CockpitMcpFeatureCategory> get categories => featureCategories;

  @override
  bool get enabledByDefault => isEnabledByDefault;

  @override
  Future<Map<String, Object?>> call(Map<String, Object?> arguments) async {
    try {
      final value = await _action(await client(), arguments);
      final encodedBytes = utf8.encode(jsonEncode(value)).length;
      if (encodedBytes > cockpitSupervisorMaximumResponseBytes) {
        throw CockpitMcpError(
          code: -32000,
          message: 'MCP tool output exceeds 1 MiB.',
          data: <String, Object?>{
            'code': 'outputTooLarge',
            'actualBytes': encodedBytes,
            'maxBytes': cockpitSupervisorMaximumResponseBytes,
            'hint':
                'Narrow output using smaller maxLines/maxErrors/maxEntries/limit '
                'or view/profile: brief, or write large payloads via artifact_read '
                'or CLI --save/--output.',
          },
        );
      }
      return <String, Object?>{
        'content': <Object?>[
          <String, Object?>{
            'type': 'text',
            'text': cockpitMcpCompactToolSummary(name, value),
          },
        ],
        'structuredContent': value,
      };
    } on CockpitMcpError {
      rethrow;
    } on CockpitSupervisorClientException catch (error) {
      throw CockpitMcpError(
        code: -32000,
        message: error.message,
        data: <String, Object?>{
          'apiCode': error.code,
          if (error.apiError != null) 'apiError': error.apiError!.toJson(),
        },
      );
    } on CockpitApplicationServiceException catch (error) {
      throw CockpitMcpError.internal(
        error.message,
        details: <String, Object?>{'apiCode': error.code, ...error.details},
      );
    } on FormatException catch (error) {
      throw CockpitMcpError.invalidArguments(error.message);
    } on ArgumentError catch (error) {
      throw CockpitMcpError.invalidArguments(
        error.message?.toString() ?? error.toString(),
        details: const <String, Object?>{
          'code': 'invalidArgument',
          'hint': 'Verify argument values and formats against inputSchema.',
        },
      );
    } on StateError catch (error) {
      throw CockpitMcpError.internal(
        error.message,
        details: const <String, Object?>{
          'code': 'invalidState',
          'hint': 'Check daemon, workspace, and session state before retrying.',
        },
      );
    } on FileSystemException catch (error) {
      throw CockpitMcpError.internal(
        '${error.message}'
        '${error.osError == null ? '' : ': ${error.osError!.message}'}',
        details: <String, Object?>{
          'code': 'fileSystemError',
          if (error.path != null) 'path': error.path!,
          'hint':
              'Verify the path exists, is accessible, and is inside an allowed root.',
        },
      );
    }
  }
}

/// Truncates [text] to at most [maxCodeUnits] UTF-16 code units without
/// splitting a surrogate pair.
String _truncateUtf16Safe(String text, int maxCodeUnits) {
  if (maxCodeUnits <= 0) return '';
  if (text.length <= maxCodeUnits) return text;
  var end = maxCodeUnits;
  final last = text.codeUnitAt(end - 1);
  if (last >= 0xD800 && last <= 0xDBFF) {
    end -= 1;
  }
  return text.substring(0, end);
}

String cockpitMcpCompactToolSummary(
  String toolName,
  Map<String, Object?> value,
) {
  const maxLength = 512;
  String clip(String text, int limit) =>
      text.length <= limit ? text : '${_truncateUtf16Safe(text, limit - 3)}...';

  final facts = <String>[];
  void add(String key, Object? candidate) {
    if (candidate is String) {
      facts.add('$key=${clip(candidate, 80)}');
    } else if (candidate is num || candidate is bool) {
      facts.add('$key=$candidate');
    } else if (candidate is List<Object?>) {
      facts.add('$key=${candidate.length}');
    }
  }

  for (final key in const <String>[
    'outcome',
    'status',
    'phase',
    'valid',
    'lifecycle',
    'runId',
    'operationId',
    'rootId',
    'workspaceId',
    'targetId',
    'sessionId',
    'appId',
    'documentId',
    'artifactId',
    'path',
    'format',
    'stepCount',
    'sizeBytes',
    'totalCount',
    'afterSequence',
    'complete',
    'receiving',
    'truncated',
  ]) {
    add(key, value[key]);
    if (facts.length >= 6) break;
  }

  if (value['items'] is List<Object?> && facts.length < 7) {
    add('items', value['items']);
  }
  if (value['diagnostics'] is List<Object?> && facts.length < 7) {
    add('diagnostics', value['diagnostics']);
  }

  final output = value['output'];
  if (output is Map<Object?, Object?>) {
    for (final key in const <String>[
      'exitCode',
      'diagnosticCount',
      'errorCount',
      'testCount',
      'matchedFileCount',
      'totalMatches',
      'truncated',
    ]) {
      add(key, output[key]);
      if (facts.length >= 8) break;
    }
  }

  final failure = value['failure'];
  if (failure is Map<Object?, Object?>) {
    final primary = failure['primary'];
    if (primary is Map<Object?, Object?>) {
      add('code', primary['code']);
      add('message', primary['message']);
    }
  }

  if (facts.isNotEmpty) {
    return clip('$toolName: ${facts.join(' ')}', maxLength);
  }
  if (value.isEmpty) {
    return '$toolName completed.';
  }
  return clip('$toolName: ${jsonEncode(value)}', maxLength);
}
