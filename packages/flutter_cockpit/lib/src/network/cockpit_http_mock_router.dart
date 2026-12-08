import '../mock/cockpit_mock_http_rule.dart';
import '../mock/cockpit_mock_rule_state.dart';

/// Decides which rule of a scenario, if any, answers an HTTP request.
///
/// Rules are consulted in document order and the first match wins, so a
/// scenario reads like a lookup table. A rule with `times` stops matching
/// once it has answered that many requests.
final class CockpitHttpMockRouter {
  /// Creates a router over [rules].
  CockpitHttpMockRouter(List<CockpitMockHttpRule> rules)
    : _rules = <_RoutedRule>[for (final rule in rules) _RoutedRule(rule)];

  final List<_RoutedRule> _rules;

  /// The rule answering [method] and [uri], or null to reach the network.
  ///
  /// Matching counts as a hit for the returned rule.
  CockpitMockHttpRule? match(String method, Uri uri) {
    final uppercasedMethod = method.toUpperCase();
    final path = uri.path.isEmpty ? '/' : uri.path;
    for (final rule in _rules) {
      if (rule.exhausted || !rule.matches(uppercasedMethod, path, uri)) {
        continue;
      }
      rule.hits += 1;
      return rule.rule;
    }
    return null;
  }

  /// Every rule with the number of requests it answered.
  List<CockpitMockRuleState> get ruleStates =>
      List<CockpitMockRuleState>.unmodifiable([
        for (final rule in _rules)
          CockpitMockRuleState(id: rule.rule.id, hits: rule.hits),
      ]);
}

final class _RoutedRule {
  _RoutedRule(this.rule) : _path = RegExp(_compile(rule.path));

  final CockpitMockHttpRule rule;
  final RegExp _path;
  int hits = 0;

  bool get exhausted {
    final times = rule.times;
    return times != null && hits >= times;
  }

  bool matches(String method, String path, Uri uri) {
    final expectedMethod = rule.method;
    if (expectedMethod != null && expectedMethod != method) {
      return false;
    }
    final host = rule.host;
    if (host != null &&
        (uri.host.toLowerCase() != host ||
            (rule.port != null && uri.port != rule.port))) {
      return false;
    }
    if (!_path.hasMatch(path)) {
      return false;
    }
    final query = uri.queryParametersAll;
    for (final entry in rule.query.entries) {
      if (!query.containsKey(entry.key) ||
          !query[entry.key]!.contains(entry.value)) {
        return false;
      }
    }
    return true;
  }

  /// `*` matches within one path segment, `**` matches across segments.
  static String _compile(String pattern) {
    const star = 0x2a; // '*'
    final expression = StringBuffer('^');
    for (var index = 0; index < pattern.length;) {
      if (pattern.codeUnitAt(index) == star) {
        final crossesSegment =
            index + 1 < pattern.length && pattern.codeUnitAt(index + 1) == star;
        expression.write(crossesSegment ? '.*' : '[^/]*');
        index += crossesSegment ? 2 : 1;
      } else {
        expression.write(RegExp.escape(pattern[index]));
        index += 1;
      }
    }
    return '${expression.toString()}\$';
  }
}
