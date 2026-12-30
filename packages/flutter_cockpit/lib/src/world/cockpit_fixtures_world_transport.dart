import 'dart:async';

import 'package:cockpit_protocol/cockpit_protocol.dart';

import 'cockpit_world_asset_store.dart';
import 'cockpit_world_transport.dart';

typedef CockpitWorldFixtureApply =
    FutureOr<void> Function(Map<String, Object?> arguments);
typedef CockpitWorldFixtureTeardown = FutureOr<void> Function();
typedef CockpitWorldFixtureFallbackInvoker =
    FutureOr<void> Function(String name, Map<String, Object?> arguments);

/// Registered L4 application fixture with optional rollback/teardown hook.
final class CockpitWorldFixtureHandler {
  const CockpitWorldFixtureHandler({
    required this.name,
    required this.apply,
    this.teardown,
  });

  final String name;
  final CockpitWorldFixtureApply apply;
  final CockpitWorldFixtureTeardown? teardown;
}

/// Transport driving L4 `world.fixtures` in order with LIFO teardown on clear,
/// replacement apply, or partial failure.
final class CockpitFixturesWorldTransport implements CockpitWorldTransport {
  CockpitFixturesWorldTransport({
    Iterable<CockpitWorldFixtureHandler> fixtures =
        const <CockpitWorldFixtureHandler>[],
    CockpitWorldFixtureFallbackInvoker? fallbackInvoker,
  }) : _handlers = _indexHandlers(fixtures),
       _fallbackInvoker = fallbackInvoker;

  final Map<String, CockpitWorldFixtureHandler> _handlers;
  final CockpitWorldFixtureFallbackInvoker? _fallbackInvoker;
  final List<CockpitWorldFixtureTeardown> _appliedTeardowns =
      <CockpitWorldFixtureTeardown>[];
  final Map<String, int> _hitCounts = <String, int>{};

  @override
  String get id => 'fixtures';

  @override
  int get unmatchedCount => 0;

  @override
  List<CockpitWorldRuleState> get ruleStates =>
      List<CockpitWorldRuleState>.unmodifiable(<CockpitWorldRuleState>[
        for (final entry in _hitCounts.entries)
          CockpitWorldRuleState(
            id: entry.key,
            transport: id,
            hits: entry.value,
          ),
      ]);

  @override
  Future<void> apply(CockpitWorld? world, CockpitWorldAssetStore assets) async {
    final fixtures = world?.fixtures ?? const <CockpitWorldFixture>[];
    if (_fallbackInvoker == null) {
      for (final fixture in fixtures) {
        if (!_handlers.containsKey(fixture.name)) {
          throw StateError('Unknown world fixture "${fixture.name}".');
        }
      }
    }

    await _teardownApplied();
    if (fixtures.isEmpty) {
      return;
    }

    for (final fixture in fixtures) {
      final handler = _handlers[fixture.name];
      try {
        if (handler != null) {
          await handler.apply(fixture.arguments);
        } else {
          await _fallbackInvoker!(fixture.name, fixture.arguments);
        }
      } on Object {
        await _teardownApplied(suppressErrors: true);
        rethrow;
      }
      _hitCounts[fixture.name] = (_hitCounts[fixture.name] ?? 0) + 1;
      final teardown = handler?.teardown;
      if (teardown != null) {
        _appliedTeardowns.add(teardown);
      }
    }
  }

  @override
  Future<void> dispose() => _teardownApplied(suppressErrors: true);

  Future<void> _teardownApplied({bool suppressErrors = false}) async {
    final pending = _appliedTeardowns.toList(growable: false);
    _appliedTeardowns.clear();
    _hitCounts.clear();

    Object? firstError;
    StackTrace? firstStackTrace;
    for (var i = pending.length - 1; i >= 0; i -= 1) {
      try {
        await pending[i]();
      } on Object catch (error, stackTrace) {
        firstError ??= error;
        firstStackTrace ??= stackTrace;
      }
    }
    if (!suppressErrors && firstError != null) {
      Error.throwWithStackTrace(firstError, firstStackTrace!);
    }
  }

  static Map<String, CockpitWorldFixtureHandler> _indexHandlers(
    Iterable<CockpitWorldFixtureHandler> fixtures,
  ) {
    final indexed = <String, CockpitWorldFixtureHandler>{};
    for (final fixture in fixtures) {
      if (fixture.name.trim().isEmpty) {
        throw ArgumentError.value(
          fixture.name,
          'fixtures',
          'World fixture name must not be empty.',
        );
      }
      if (indexed.containsKey(fixture.name)) {
        throw ArgumentError.value(
          fixture.name,
          'fixtures',
          'Duplicate world fixture "${fixture.name}".',
        );
      }
      indexed[fixture.name] = fixture;
    }
    return Map<String, CockpitWorldFixtureHandler>.unmodifiable(indexed);
  }
}
