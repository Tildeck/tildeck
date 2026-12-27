//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class SharedPush {
  /// Returns a new [SharedPush] instance.
  SharedPush({
    this.changes = const [],
    required this.generation,
  });

  List<NewSharedRecord> changes;

  /// Minimum value: 1
  int generation;

  @override
  bool operator ==(Object other) => identical(this, other) || other is SharedPush &&
    _deepEquality.equals(other.changes, changes) &&
    other.generation == generation;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (changes.hashCode) +
    (generation.hashCode);

  @override
  String toString() => 'SharedPush[changes=$changes, generation=$generation]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'changes'] = this.changes;
      json[r'generation'] = this.generation;
    return json;
  }

  /// Returns a new [SharedPush] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static SharedPush? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'changes'), 'Required key "SharedPush[changes]" is missing from JSON.');
        assert(json[r'changes'] != null, 'Required key "SharedPush[changes]" has a null value in JSON.');
        assert(json.containsKey(r'generation'), 'Required key "SharedPush[generation]" is missing from JSON.');
        assert(json[r'generation'] != null, 'Required key "SharedPush[generation]" has a null value in JSON.');
        return true;
      }());

      return SharedPush(
        changes: NewSharedRecord.listFromJson(json[r'changes']),
        generation: mapValueOfType<int>(json, r'generation')!,
      );
    }
    return null;
  }

  static List<SharedPush> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <SharedPush>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = SharedPush.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, SharedPush> mapFromJson(dynamic json) {
    final map = <String, SharedPush>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = SharedPush.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of SharedPush-objects as value to a dart map
  static Map<String, List<SharedPush>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<SharedPush>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = SharedPush.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'changes',
    'generation',
  };
}

