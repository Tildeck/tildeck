//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class SharedPull {
  /// Returns a new [SharedPull] instance.
  SharedPull({
    required this.generation,
    required this.more,
    this.records = const [],
    required this.revision,
  });

  int generation;

  bool more;

  List<SharedRecordView> records;

  /// The cursor to pull from next time
  int revision;

  @override
  bool operator ==(Object other) => identical(this, other) || other is SharedPull &&
    other.generation == generation &&
    other.more == more &&
    _deepEquality.equals(other.records, records) &&
    other.revision == revision;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (generation.hashCode) +
    (more.hashCode) +
    (records.hashCode) +
    (revision.hashCode);

  @override
  String toString() => 'SharedPull[generation=$generation, more=$more, records=$records, revision=$revision]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'generation'] = this.generation;
      json[r'more'] = this.more;
      json[r'records'] = this.records;
      json[r'revision'] = this.revision;
    return json;
  }

  /// Returns a new [SharedPull] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static SharedPull? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'generation'), 'Required key "SharedPull[generation]" is missing from JSON.');
        assert(json[r'generation'] != null, 'Required key "SharedPull[generation]" has a null value in JSON.');
        assert(json.containsKey(r'more'), 'Required key "SharedPull[more]" is missing from JSON.');
        assert(json[r'more'] != null, 'Required key "SharedPull[more]" has a null value in JSON.');
        assert(json.containsKey(r'records'), 'Required key "SharedPull[records]" is missing from JSON.');
        assert(json[r'records'] != null, 'Required key "SharedPull[records]" has a null value in JSON.');
        assert(json.containsKey(r'revision'), 'Required key "SharedPull[revision]" is missing from JSON.');
        assert(json[r'revision'] != null, 'Required key "SharedPull[revision]" has a null value in JSON.');
        return true;
      }());

      return SharedPull(
        generation: mapValueOfType<int>(json, r'generation')!,
        more: mapValueOfType<bool>(json, r'more')!,
        records: SharedRecordView.listFromJson(json[r'records']),
        revision: mapValueOfType<int>(json, r'revision')!,
      );
    }
    return null;
  }

  static List<SharedPull> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <SharedPull>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = SharedPull.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, SharedPull> mapFromJson(dynamic json) {
    final map = <String, SharedPull>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = SharedPull.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of SharedPull-objects as value to a dart map
  static Map<String, List<SharedPull>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<SharedPull>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = SharedPull.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'generation',
    'more',
    'records',
    'revision',
  };
}

