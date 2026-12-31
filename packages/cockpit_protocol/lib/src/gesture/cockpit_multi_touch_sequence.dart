import 'package:collection/collection.dart';

import '../foundation/cockpit_enum.dart';
import '../foundation/cockpit_json_read.dart';

enum CockpitMultiTouchPhase {
  down,
  move,
  up;

  static CockpitMultiTouchPhase fromJson(
    Object? json, {
    String path = r'$.phase',
  }) => cockpitEnumFromJson(json, values, path);
}

final class CockpitMultiTouchStep {
  /// Creates a CockpitMultiTouchStep.
  const CockpitMultiTouchStep({
    required this.pointer,
    required this.phase,
    required this.atMs,
    required this.dx,
    required this.dy,
  });

  final int pointer;
  final CockpitMultiTouchPhase phase;
  final int atMs;
  final double dx;
  final double dy;

  /// Encodes this CockpitMultiTouchStep as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'pointer': pointer,
    'phase': phase.name,
    'atMs': atMs,
    'dx': dx,
    'dy': dy,
  };

  /// Decodes a CockpitMultiTouchStep from a JSON object.
  factory CockpitMultiTouchStep.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    return CockpitMultiTouchStep(
      pointer: cockpitReadInt(json['pointer'], '$path.pointer'),
      phase: CockpitMultiTouchPhase.fromJson(
        json['phase'],
        path: '$path.phase',
      ),
      atMs: cockpitReadInt(json['atMs'], '$path.atMs'),
      dx: cockpitReadDouble(json['dx'], '$path.dx'),
      dy: cockpitReadDouble(json['dy'], '$path.dy'),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitMultiTouchStep &&
            other.pointer == pointer &&
            other.phase == phase &&
            other.atMs == atMs &&
            other.dx == dx &&
            other.dy == dy;
  }

  @override
  int get hashCode => Object.hash(pointer, phase, atMs, dx, dy);
}

final class CockpitMultiTouchSequence {
  /// Creates a CockpitMultiTouchSequence.
  const CockpitMultiTouchSequence({required this.steps});

  final List<CockpitMultiTouchStep> steps;

  static const ListEquality<CockpitMultiTouchStep> _stepEquality =
      ListEquality<CockpitMultiTouchStep>();

  /// Encodes this CockpitMultiTouchSequence as a JSON object.
  Map<String, Object?> toJson() => <String, Object?>{
    'steps': steps.map((step) => step.toJson()).toList(growable: false),
  };

  /// Decodes a CockpitMultiTouchSequence from a JSON object.
  factory CockpitMultiTouchSequence.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    final rawSteps = json['steps'] == null
        ? const <Object?>[]
        : cockpitReadList(json['steps'], '$path.steps');
    return CockpitMultiTouchSequence(
      steps: <CockpitMultiTouchStep>[
        for (var index = 0; index < rawSteps.length; index += 1)
          CockpitMultiTouchStep.fromJson(
            cockpitReadObject(rawSteps[index], '$path.steps[$index]'),
            path: '$path.steps[$index]',
          ),
      ],
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitMultiTouchSequence &&
            _stepEquality.equals(other.steps, steps);
  }

  @override
  int get hashCode => _stepEquality.hash(steps);
}
