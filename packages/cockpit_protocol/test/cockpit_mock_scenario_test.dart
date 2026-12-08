import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:test/test.dart';

void main() {
  group('CockpitMockScenario', () {
    test('round-trips a scenario document', () {
      final scenario = CockpitMockScenario.fromJson(const {
        'scenario': 'checkout-error',
        'http': [
          {
            'id': 'cart-500',
            'path': '/api/cart*',
            'status': 500,
            'body': {'message': 'upstream unavailable'},
          },
        ],
      });

      const text =
          '{"scenario":"checkout-error","http":[{"id":"cart-500","path":'
          '"/api/cart*","status":500,"body":{"message":"upstream unavailable"}}]}';

      expect(scenario.toJsonText(), text);
      expect(scenario.encodedByteLength, text.length);
      expect(CockpitMockScenario.fromJson(scenario.toJson()), scenario);
      expect(scenario.toJson(), {
        'scenario': 'checkout-error',
        'http': [
          {
            'id': 'cart-500',
            'path': '/api/cart*',
            'status': 500,
            'body': {'message': 'upstream unavailable'},
          },
        ],
      });
    });

    test('allows a scenario without rules and any script for its name', () {
      expect(
        CockpitMockScenario.fromJson(const {'scenario': 'baseline'}).http,
        isEmpty,
      );
      expect(
        CockpitMockScenario.fromJson(const {'scenario': '结算异常'}).name,
        '结算异常',
      );
    });

    test('rejects malformed scenarios', () {
      final cases = <String, Map<String, Object?>>{
        'missing name': {'http': []},
        'unknown transport': {'scenario': 'a', 'channel': []},
        'unknown field': {'scenario': 'a', 'name': 'b'},
        'blank name': {'scenario': ''},
        'name with whitespace': {'scenario': 'slow network'},
        'name with control character': {'scenario': 'a\u0000b'},
        'long name': {'scenario': 'a' * 65},
        'non-list rules': {'scenario': 'a', 'http': {}},
        'non-object rule': {
          'scenario': 'a',
          'http': ['x'],
        },
        'malformed rule': {
          'scenario': 'a',
          'http': [
            {'id': 'a'},
          ],
        },
      };

      for (final entry in cases.entries) {
        expect(
          () => CockpitMockScenario.fromJson(entry.value),
          throwsFormatException,
          reason: entry.key,
        );
      }
    });

    test('rejects duplicate rule ids', () {
      expect(
        () => CockpitMockScenario.fromJson(const {
          'scenario': 'a',
          'http': [
            {'id': 'r', 'path': '/a'},
            {'id': 'r', 'path': '/b'},
          ],
        }),
        throwsFormatException,
      );
    });

    test('bounds the rule count', () {
      List<Map<String, Object?>> rules(int count) => [
        for (var index = 0; index < count; index += 1)
          {'id': 'r$index', 'path': '/a'},
      ];

      expect(
        CockpitMockScenario.fromJson({
          'scenario': 'a',
          'http': rules(cockpitMockRuleMaximumCount),
        }).http,
        hasLength(cockpitMockRuleMaximumCount),
      );
      expect(
        () => CockpitMockScenario.fromJson({
          'scenario': 'a',
          'http': rules(cockpitMockRuleMaximumCount + 1),
        }),
        throwsFormatException,
      );
    });

    test('bounds the encoded scenario', () {
      Map<String, Object?> scenario(int ruleCount) => {
        'scenario': 'a',
        'http': [
          for (var index = 0; index < ruleCount; index += 1)
            {'id': 'r$index', 'path': '/a', 'body': 'a' * 110000},
        ],
      };

      expect(() => CockpitMockScenario.fromJson(scenario(4)), returnsNormally);
      expect(
        () => CockpitMockScenario.fromJson(scenario(5)),
        throwsFormatException,
      );
    });
  });
}
