import 'package:collection/collection.dart';

import '../foundation/cockpit_json_read.dart';
import 'cockpit_runtime_event.dart';
import 'cockpit_runtime_query.dart';

final class CockpitRuntimeSnapshot {
  /// Creates a CockpitRuntimeSnapshot.
  const CockpitRuntimeSnapshot({
    required this.totalEntryCount,
    required this.errorCount,
    required this.warningCount,
    required this.entries,
    this.capturedEntryCount = 0,
    this.query = const CockpitRuntimeQuery(),
    this.truncated = false,
  });

  final int totalEntryCount;
  final int errorCount;
  final int warningCount;
  final List<CockpitRuntimeEvent> entries;
  final int capturedEntryCount;
  final CockpitRuntimeQuery query;
  final bool truncated;

  static const ListEquality<CockpitRuntimeEvent> _entryEquality =
      ListEquality<CockpitRuntimeEvent>();

  /// Encodes this CockpitRuntimeSnapshot as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'totalEntryCount': totalEntryCount,
    'errorCount': errorCount,
    'warningCount': warningCount,
    'entries': entries.map((entry) => entry.toJson()).toList(growable: false),
    'capturedEntryCount': capturedEntryCount,
    'query': query.toJson(),
    'truncated': truncated,
  };

  /// Decodes a CockpitRuntimeSnapshot from a JSON object.
  factory CockpitRuntimeSnapshot.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    final queryJson = cockpitReadOptionalObject(json['query'], '$path.query');
    final rawEntries = json['entries'] == null
        ? const <Object?>[]
        : cockpitReadList(json['entries'], '$path.entries');
    return CockpitRuntimeSnapshot(
      totalEntryCount:
          cockpitReadOptionalInt(
            json['totalEntryCount'],
            '$path.totalEntryCount',
          ) ??
          0,
      errorCount:
          cockpitReadOptionalInt(json['errorCount'], '$path.errorCount') ?? 0,
      warningCount:
          cockpitReadOptionalInt(json['warningCount'], '$path.warningCount') ??
          0,
      entries: <CockpitRuntimeEvent>[
        for (var index = 0; index < rawEntries.length; index += 1)
          CockpitRuntimeEvent.fromJson(
            cockpitReadObject(rawEntries[index], '$path.entries[$index]'),
            path: '$path.entries[$index]',
          ),
      ],
      capturedEntryCount:
          cockpitReadOptionalInt(
            json['capturedEntryCount'],
            '$path.capturedEntryCount',
          ) ??
          0,
      query: queryJson == null
          ? const CockpitRuntimeQuery()
          : CockpitRuntimeQuery.fromJson(queryJson),
      truncated:
          cockpitReadOptionalBool(json['truncated'], '$path.truncated') ??
          false,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitRuntimeSnapshot &&
            other.totalEntryCount == totalEntryCount &&
            other.errorCount == errorCount &&
            other.warningCount == warningCount &&
            _entryEquality.equals(other.entries, entries) &&
            other.capturedEntryCount == capturedEntryCount &&
            other.query == query &&
            other.truncated == truncated;
  }

  @override
  int get hashCode => Object.hash(
    totalEntryCount,
    errorCount,
    warningCount,
    _entryEquality.hash(entries),
    capturedEntryCount,
    query,
    truncated,
  );
}
