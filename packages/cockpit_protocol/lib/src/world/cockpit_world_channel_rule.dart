import 'package:collection/collection.dart';

import '../foundation/cockpit_foundation_value_reader.dart';
import 'cockpit_world_limits.dart';
import 'cockpit_world_validation.dart';

/// Codec used by a platform channel rule.
enum CockpitWorldChannelCodec { standard, json, string }

/// Whether a platform channel rule intercepts outbound method calls or injects
/// inbound EventChannel events.
enum CockpitWorldChannelKind { method, eventStream }

/// Exact system channel names that Cockpit refuses to intercept.
const Set<String> cockpitWorldBlockedChannels = <String>{
  'flutter/textinput',
  'flutter/keyevent',
  'flutter/accessibility',
  'flutter/lifecycle',
  'flutter/navigation',
  'flutter/platform_views',
};

/// Channel name prefixes that Cockpit refuses to intercept.
const List<String> cockpitWorldBlockedChannelPrefixes = <String>[
  'dev.cockpit.',
];

bool _isBlockedChannel(String name) =>
    cockpitWorldBlockedChannels.contains(name) ||
    cockpitWorldBlockedChannelPrefixes.any(name.startsWith);

/// Synthetic `PlatformException` payload for a channel rule or stream event.
final class CockpitWorldChannelError {
  CockpitWorldChannelError({
    required String code,
    this.message,
    Object? details,
  }) : code = CockpitFoundationValueReader.string(
         code,
         r'$.code',
         maximum: 128,
       ),
       details = details == null
           ? null
           : CockpitFoundationValueReader.jsonValue(details, r'$.details') {
    if (message != null && message!.length > 4096) {
      throw const FormatException(
        'Channel error message exceeds 4096 characters.',
      );
    }
  }

  final String code;
  final String? message;
  final Object? details;

  static const DeepCollectionEquality _deep = DeepCollectionEquality();

  Map<String, Object?> toJson() => <String, Object?>{
    'code': code,
    if (message != null) 'message': message,
    if (details != null) 'details': details,
  };

  factory CockpitWorldChannelError.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    CockpitFoundationValueReader.keys(
      json,
      const <String>{'code', 'message', 'details'},
      path,
      required: const <String>{'code'},
    );
    if (json.containsKey('message') && json['message'] == null) {
      throw FormatException(
        'Channel error message must not be null at $path.message.',
      );
    }
    if (json.containsKey('details') && json['details'] == null) {
      throw FormatException(
        'Channel error details must not be null at $path.details.',
      );
    }
    return CockpitWorldChannelError(
      code: CockpitFoundationValueReader.string(
        json['code'],
        '$path.code',
        maximum: 128,
      ),
      message: json.containsKey('message')
          ? CockpitFoundationValueReader.boundedString(
              json['message'],
              '$path.message',
              maximum: 4096,
            )
          : null,
      details: json.containsKey('details')
          ? CockpitFoundationValueReader.jsonValue(
              json['details'],
              '$path.details',
            )
          : null,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitWorldChannelError &&
            other.code == code &&
            other.message == message &&
            _deep.equals(other.details, details);
  }

  @override
  int get hashCode => Object.hash(code, message, _deep.hash(details));
}

/// One inbound event injected into an `EventChannel`.
final class CockpitWorldChannelEvent {
  CockpitWorldChannelEvent.value(Object? value, {this.delayMs = 0})
    : value = CockpitFoundationValueReader.jsonValue(value, r'$.value'),
      error = null,
      isError = false {
    validateDelayMs(delayMs, cockpitWorldDelayMaximumMs, r'$.delayMs');
  }

  CockpitWorldChannelEvent.error(
    CockpitWorldChannelError this.error, {
    this.delayMs = 0,
  }) : value = null,
       isError = true {
    validateDelayMs(delayMs, cockpitWorldDelayMaximumMs, r'$.delayMs');
  }

  final int delayMs;
  final Object? value;
  final CockpitWorldChannelError? error;

  /// True when this event delivers [error]; false when it delivers [value]
  /// (which may legitimately be `null`).
  final bool isError;

  static const DeepCollectionEquality _deep = DeepCollectionEquality();

  Map<String, Object?> toJson() => <String, Object?>{
    if (delayMs != 0) 'delayMs': delayMs,
    if (isError) 'error': error!.toJson() else 'value': value,
  };

  factory CockpitWorldChannelEvent.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    CockpitFoundationValueReader.keys(json, const <String>{
      'delayMs',
      'value',
      'error',
    }, path);
    final hasValue = json.containsKey('value');
    final hasError = json.containsKey('error');
    if (hasValue == hasError) {
      throw FormatException(
        'Channel event requires exactly one of value or error at $path.',
      );
    }
    final delayMs = json.containsKey('delayMs')
        ? CockpitFoundationValueReader.integer(
            json['delayMs'],
            '$path.delayMs',
            min: 0,
            max: cockpitWorldDelayMaximumMs,
          )
        : 0;
    if (hasError) {
      return CockpitWorldChannelEvent.error(
        CockpitWorldChannelError.fromJson(
          CockpitFoundationValueReader.object(json['error'], '$path.error'),
          path: '$path.error',
        ),
        delayMs: delayMs,
      );
    }
    return CockpitWorldChannelEvent.value(
      CockpitFoundationValueReader.jsonValue(json['value'], '$path.value'),
      delayMs: delayMs,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitWorldChannelEvent &&
            other.delayMs == delayMs &&
            other.isError == isError &&
            _deep.equals(other.value, value) &&
            other.error == error;
  }

  @override
  int get hashCode => Object.hash(delayMs, isError, _deep.hash(value), error);
}

/// One platform channel rule in a `cockpit.world/v1` declaration.
final class CockpitWorldChannelRule {
  CockpitWorldChannelRule({
    required String id,
    required String name,
    this.codec = CockpitWorldChannelCodec.standard,
    this.kind = CockpitWorldChannelKind.method,
    this.method,
    Object? argsMatch,
    Object? result,
    this.error,
    List<CockpitWorldChannelEvent> events = const <CockpitWorldChannelEvent>[],
  }) : id = CockpitFoundationValueReader.id(id, r'$.id'),
       name = validateWorldTokenNoControl(name, r'$.name', maximum: 256),
       argsMatch = argsMatch == null
           ? null
           : CockpitFoundationValueReader.jsonValue(argsMatch, r'$.argsMatch'),
       result = result == null
           ? null
           : CockpitFoundationValueReader.jsonValue(result, r'$.result'),
       events = List<CockpitWorldChannelEvent>.unmodifiable(events) {
    if (_isBlockedChannel(this.name)) {
      throw FormatException(
        'Channel "${this.name}" is a blocked system channel and cannot be mocked.',
      );
    }
    if (this.events.length > cockpitWorldEventMaximumCount) {
      throw const FormatException(
        'Channel rule declares at most $cockpitWorldEventMaximumCount events.',
      );
    }
    switch (kind) {
      case CockpitWorldChannelKind.method:
        if (method == null || method!.trim().isEmpty || method!.length > 128) {
          throw const FormatException(
            'A method channel rule requires a non-empty method (max 128 chars).',
          );
        }
        rejectControlChars(method!, r'$.method');
        if (this.result != null && error != null) {
          throw const FormatException(
            'A method channel rule cannot declare both result and error.',
          );
        }
        if (this.events.isNotEmpty) {
          throw const FormatException(
            'A method channel rule cannot declare events.',
          );
        }
      case CockpitWorldChannelKind.eventStream:
        if (this.events.isEmpty) {
          throw const FormatException(
            'An eventStream channel rule requires non-empty events.',
          );
        }
        if (method != null ||
            this.argsMatch != null ||
            this.result != null ||
            error != null) {
          throw const FormatException(
            'An eventStream channel rule cannot declare method, argsMatch, result, or error.',
          );
        }
    }
  }

  final String id;
  final String name;
  final CockpitWorldChannelCodec codec;
  final CockpitWorldChannelKind kind;
  final String? method;
  final Object? argsMatch;
  final Object? result;
  final CockpitWorldChannelError? error;
  final List<CockpitWorldChannelEvent> events;

  static const DeepCollectionEquality _deep = DeepCollectionEquality();

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    if (codec != CockpitWorldChannelCodec.standard) 'codec': codec.name,
    if (kind != CockpitWorldChannelKind.method) 'kind': kind.name,
    if (method != null) 'method': method,
    if (argsMatch != null) 'argsMatch': argsMatch,
    if (result != null) 'result': result,
    if (error != null) 'error': error!.toJson(),
    if (events.isNotEmpty)
      'events': events.map((e) => e.toJson()).toList(growable: false),
  };

  factory CockpitWorldChannelRule.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    CockpitFoundationValueReader.keys(
      json,
      const <String>{
        'id',
        'name',
        'codec',
        'kind',
        'method',
        'argsMatch',
        'result',
        'error',
        'events',
      },
      path,
      required: const <String>{'id', 'name'},
    );
    final codec = json.containsKey('codec')
        ? parseWorldEnum(
            json['codec'],
            CockpitWorldChannelCodec.values,
            '$path.codec',
          )
        : CockpitWorldChannelCodec.standard;
    final kind = json.containsKey('kind')
        ? parseWorldEnum(
            json['kind'],
            CockpitWorldChannelKind.values,
            '$path.kind',
          )
        : CockpitWorldChannelKind.method;

    final hasResult = json.containsKey('result');
    final hasError = json.containsKey('error');
    final hasEvents = json.containsKey('events');

    switch (kind) {
      case CockpitWorldChannelKind.method:
        if (!json.containsKey('method') || json['method'] == null) {
          throw FormatException(
            'A method channel rule requires "method" at $path.',
          );
        }
        if (hasResult && hasError) {
          throw FormatException(
            'A method channel rule cannot declare both "result" and "error" at $path.',
          );
        }
        if (hasError && json['error'] == null) {
          throw FormatException(
            'Channel error must not be null at $path.error.',
          );
        }
        if (hasEvents) {
          throw FormatException(
            'A method channel rule cannot declare "events" at $path.',
          );
        }
      case CockpitWorldChannelKind.eventStream:
        if (!hasEvents || json['events'] == null) {
          throw FormatException(
            'An eventStream channel rule requires non-empty "events" at $path.',
          );
        }
        rejectExplicitKeys(
          json,
          const <String>['method', 'argsMatch', 'result', 'error'],
          path,
          'An eventStream channel rule cannot declare method fields',
        );
    }

    final events = <CockpitWorldChannelEvent>[];
    if (hasEvents) {
      final rawEvents = CockpitFoundationValueReader.list(
        json['events'],
        '$path.events',
      );
      if (rawEvents.length > cockpitWorldEventMaximumCount) {
        throw FormatException(
          'Channel rule declares at most $cockpitWorldEventMaximumCount events at $path.events.',
        );
      }
      for (var i = 0; i < rawEvents.length; i += 1) {
        final eventPath = '$path.events[$i]';
        events.add(
          CockpitWorldChannelEvent.fromJson(
            CockpitFoundationValueReader.object(rawEvents[i], eventPath),
            path: eventPath,
          ),
        );
      }
    }

    return CockpitWorldChannelRule(
      id: CockpitFoundationValueReader.id(json['id'], '$path.id'),
      name: validateWorldTokenNoControl(
        json['name'],
        '$path.name',
        maximum: 256,
      ),
      codec: codec,
      kind: kind,
      method: kind == CockpitWorldChannelKind.method
          ? CockpitFoundationValueReader.string(
              json['method'],
              '$path.method',
              maximum: 128,
            )
          : null,
      argsMatch: json['argsMatch'] == null
          ? null
          : CockpitFoundationValueReader.jsonValue(
              json['argsMatch'],
              '$path.argsMatch',
            ),
      result: hasResult
          ? CockpitFoundationValueReader.jsonValue(
              json['result'],
              '$path.result',
            )
          : null,
      error: hasError
          ? CockpitWorldChannelError.fromJson(
              CockpitFoundationValueReader.object(json['error'], '$path.error'),
              path: '$path.error',
            )
          : null,
      events: events,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitWorldChannelRule &&
            other.id == id &&
            other.name == name &&
            other.codec == codec &&
            other.kind == kind &&
            other.method == method &&
            _deep.equals(other.argsMatch, argsMatch) &&
            _deep.equals(other.result, result) &&
            other.error == error &&
            const ListEquality<CockpitWorldChannelEvent>().equals(
              other.events,
              events,
            );
  }

  @override
  int get hashCode => Object.hash(
    id,
    name,
    codec,
    kind,
    method,
    _deep.hash(argsMatch),
    _deep.hash(result),
    error,
    const ListEquality<CockpitWorldChannelEvent>().hash(events),
  );
}
