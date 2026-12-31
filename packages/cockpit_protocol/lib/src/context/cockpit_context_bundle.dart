import 'package:collection/collection.dart';

import '../foundation/cockpit_json_read.dart';
import '../model/cockpit_environment.dart';
import '../model/cockpit_observation.dart';
import '../model/cockpit_run_manifest.dart';
import '../model/cockpit_step_record.dart';

final class CockpitContextBundle {
  /// Creates a CockpitContextBundle.
  CockpitContextBundle({
    required this.manifest,
    required this.environment,
    List<CockpitStepRecord> steps = const [],
    List<CockpitObservation> observations = const [],
    required this.acceptanceMarkdown,
    required Map<String, Object?> handoff,
    Map<String, Object?> delivery = const <String, Object?>{},
  }) : steps = List.unmodifiable(steps),
       observations = List.unmodifiable(observations),
       handoff = Map.unmodifiable(handoff),
       delivery = Map.unmodifiable(delivery);

  final CockpitRunManifest manifest;
  final CockpitEnvironment environment;
  final List<CockpitStepRecord> steps;
  final List<CockpitObservation> observations;
  final String acceptanceMarkdown;
  final Map<String, Object?> handoff;
  final Map<String, Object?> delivery;

  static const ListEquality<CockpitStepRecord> _stepListEquality =
      ListEquality<CockpitStepRecord>();
  static const ListEquality<CockpitObservation> _observationListEquality =
      ListEquality<CockpitObservation>();
  static const DeepCollectionEquality _handoffEquality =
      DeepCollectionEquality();

  /// Encodes this CockpitContextBundle as a JSON object.
  Map<String, Object?> toJson() => {
    'manifest': manifest.toJson(),
    'environment': environment.toJson(),
    'steps': steps.map((step) => step.toJson()).toList(),
    'observations': observations
        .map((observation) => observation.toJson())
        .toList(),
    'acceptanceMarkdown': acceptanceMarkdown,
    'handoff': handoff,
    'delivery': delivery,
  };

  /// Decodes a CockpitContextBundle from a JSON object.
  factory CockpitContextBundle.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    final manifestJson = cockpitReadObject(json['manifest'], '$path.manifest');
    final environmentJson = cockpitReadObject(
      json['environment'],
      '$path.environment',
    );
    final rawSteps = json['steps'] == null
        ? const <Object?>[]
        : cockpitReadList(json['steps'], '$path.steps');
    final rawObservations = json['observations'] == null
        ? const <Object?>[]
        : cockpitReadList(json['observations'], '$path.observations');

    return CockpitContextBundle(
      manifest: CockpitRunManifest.fromJson(
        manifestJson,
        path: '$path.manifest',
      ),
      environment: CockpitEnvironment.fromJson(
        environmentJson,
        path: '$path.environment',
      ),
      steps: <CockpitStepRecord>[
        for (var index = 0; index < rawSteps.length; index += 1)
          CockpitStepRecord.fromJson(
            cockpitReadObject(rawSteps[index], '$path.steps[$index]'),
            path: '$path.steps[$index]',
          ),
      ],
      observations: <CockpitObservation>[
        for (var index = 0; index < rawObservations.length; index += 1)
          CockpitObservation.fromJson(
            cockpitReadObject(
              rawObservations[index],
              '$path.observations[$index]',
            ),
            path: '$path.observations[$index]',
          ),
      ],
      acceptanceMarkdown: cockpitReadString(
        json['acceptanceMarkdown'],
        '$path.acceptanceMarkdown',
      ),
      handoff:
          cockpitReadOptionalObject(json['handoff'], '$path.handoff') ??
          const <String, Object?>{},
      delivery:
          cockpitReadOptionalObject(json['delivery'], '$path.delivery') ??
          const <String, Object?>{},
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitContextBundle &&
            other.manifest == manifest &&
            other.environment == environment &&
            _stepListEquality.equals(other.steps, steps) &&
            _observationListEquality.equals(other.observations, observations) &&
            other.acceptanceMarkdown == acceptanceMarkdown &&
            _handoffEquality.equals(other.handoff, handoff) &&
            _handoffEquality.equals(other.delivery, delivery);
  }

  @override
  int get hashCode => Object.hash(
    manifest,
    environment,
    _stepListEquality.hash(steps),
    _observationListEquality.hash(observations),
    acceptanceMarkdown,
    _handoffEquality.hash(handoff),
    _handoffEquality.hash(delivery),
  );
}
