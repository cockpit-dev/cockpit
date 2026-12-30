import 'package:collection/collection.dart';

import '../foundation/cockpit_foundation_value_reader.dart';

/// One named application fixture executed in L4 after L1-L3 are applied.
final class CockpitWorldFixture {
  CockpitWorldFixture({
    required String name,
    Map<String, Object?> arguments = const <String, Object?>{},
  }) : name = CockpitFoundationValueReader.id(name, r'$.name'),
       arguments = CockpitFoundationValueReader.jsonObject(
         arguments,
         r'$.arguments',
       );

  final String name;
  final Map<String, Object?> arguments;

  static const DeepCollectionEquality _deep = DeepCollectionEquality();

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    if (arguments.isNotEmpty) 'arguments': arguments,
  };

  factory CockpitWorldFixture.fromJson(
    Map<String, Object?> json, {
    String path = r'$',
  }) {
    CockpitFoundationValueReader.keys(
      json,
      const <String>{'name', 'arguments'},
      path,
      required: const <String>{'name'},
    );
    return CockpitWorldFixture(
      name: CockpitFoundationValueReader.id(json['name'], '$path.name'),
      arguments: json.containsKey('arguments')
          ? CockpitFoundationValueReader.jsonObject(
              json['arguments'],
              '$path.arguments',
            )
          : const <String, Object?>{},
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is CockpitWorldFixture &&
            other.name == name &&
            _deep.equals(other.arguments, arguments);
  }

  @override
  int get hashCode => Object.hash(name, _deep.hash(arguments));
}
