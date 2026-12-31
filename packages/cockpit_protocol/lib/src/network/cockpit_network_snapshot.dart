import 'package:collection/collection.dart';

import '../foundation/cockpit_json_read.dart';
import 'cockpit_network_entry.dart';
import 'cockpit_network_endpoint_summary.dart';
import '../world/cockpit_world_state.dart';
import 'cockpit_network_query.dart';

final class CockpitNetworkSnapshot {
  /// Creates a CockpitNetworkSnapshot.
  const CockpitNetworkSnapshot({
    required this.totalEntryCount,
    required this.failureCount,
    required this.entries,
    this.endpointSummaries = const <CockpitNetworkEndpointSummary>[],
    this.capturedEntryCount = 0,
    this.inFlightCount = 0,
    this.query = const CockpitNetworkQuery(),
    this.truncated = false,
    this.world,
  });

  final int totalEntryCount;
  final int failureCount;
  final List<CockpitNetworkEntry> entries;
  final List<CockpitNetworkEndpointSummary> endpointSummaries;
  final int capturedEntryCount;
  final int inFlightCount;
  final CockpitNetworkQuery query;
  final bool truncated;

  /// The world state the entries were captured under.
  ///
  /// Null when the runtime has no world controller attached.
  final CockpitWorldState? world;

  static const ListEquality<CockpitNetworkEntry> _entryEquality =
      ListEquality<CockpitNetworkEntry>();
  static const ListEquality<CockpitNetworkEndpointSummary>
  _endpointSummaryEquality = ListEquality<CockpitNetworkEndpointSummary>();

  /// Encodes this CockpitNetworkSnapshot as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'totalEntryCount': totalEntryCount,
    'failureCount': failureCount,
    'entries': entries.map((entry) => entry.toJson()).toList(growable: false),
    'endpointSummaries': endpointSummaries
        .map((summary) => summary.toJson())
        .toList(growable: false),
    'capturedEntryCount': capturedEntryCount,
    'inFlightCount': inFlightCount,
    'query': query.toJson(),
    'truncated': truncated,
    if (world != null) 'world': world!.toJson(),
  };

  /// Decodes a CockpitNetworkSnapshot from a JSON object.
  factory CockpitNetworkSnapshot.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    final queryJson = cockpitReadOptionalObject(json['query'], '$path.query');
    final worldJson = cockpitReadOptionalObject(json['world'], '$path.world');
    final rawEntries = json['entries'] == null
        ? const <Object?>[]
        : cockpitReadList(json['entries'], '$path.entries');
    final rawSummaries = json['endpointSummaries'] == null
        ? const <Object?>[]
        : cockpitReadList(json['endpointSummaries'], '$path.endpointSummaries');
    return CockpitNetworkSnapshot(
      totalEntryCount:
          cockpitReadOptionalInt(
            json['totalEntryCount'],
            '$path.totalEntryCount',
          ) ??
          0,
      failureCount:
          cockpitReadOptionalInt(json['failureCount'], '$path.failureCount') ??
          0,
      entries: <CockpitNetworkEntry>[
        for (var index = 0; index < rawEntries.length; index += 1)
          CockpitNetworkEntry.fromJson(
            cockpitReadObject(rawEntries[index], '$path.entries[$index]'),
            path: '$path.entries[$index]',
          ),
      ],
      endpointSummaries: <CockpitNetworkEndpointSummary>[
        for (var index = 0; index < rawSummaries.length; index += 1)
          CockpitNetworkEndpointSummary.fromJson(
            cockpitReadObject(
              rawSummaries[index],
              '$path.endpointSummaries[$index]',
            ),
            path: '$path.endpointSummaries[$index]',
          ),
      ],
      capturedEntryCount:
          cockpitReadOptionalInt(
            json['capturedEntryCount'],
            '$path.capturedEntryCount',
          ) ??
          0,
      inFlightCount:
          cockpitReadOptionalInt(
            json['inFlightCount'],
            '$path.inFlightCount',
          ) ??
          0,
      query: queryJson == null
          ? const CockpitNetworkQuery()
          : CockpitNetworkQuery.fromJson(queryJson),
      truncated:
          cockpitReadOptionalBool(json['truncated'], '$path.truncated') ??
          false,
      world: worldJson == null
          ? null
          : CockpitWorldState.fromJson(worldJson, path: '$path.world'),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitNetworkSnapshot &&
            other.totalEntryCount == totalEntryCount &&
            other.failureCount == failureCount &&
            _entryEquality.equals(other.entries, entries) &&
            _endpointSummaryEquality.equals(
              other.endpointSummaries,
              endpointSummaries,
            ) &&
            other.capturedEntryCount == capturedEntryCount &&
            other.inFlightCount == inFlightCount &&
            other.query == query &&
            other.truncated == truncated &&
            other.world == world;
  }

  @override
  int get hashCode => Object.hash(
    totalEntryCount,
    failureCount,
    _entryEquality.hash(entries),
    _endpointSummaryEquality.hash(endpointSummaries),
    capturedEntryCount,
    inFlightCount,
    query,
    truncated,
    world,
  );
}
