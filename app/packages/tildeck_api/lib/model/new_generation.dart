//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class NewGeneration {
  /// Returns a new [NewGeneration] instance.
  NewGeneration({
    required this.event,
    this.records = const [],
    required this.revision,
    this.sealedKeys = const {},
    required this.signature,
  });

  String event;

  List<NewSharedRecord> records;

  /// The vault's revision that the records were read at
  ///
  /// Minimum value: 0
  int revision;

  /// With an event that creates or sets a shared vault: its key, sealed to everyone it newly names
  Map<String, String> sealedKeys;

  String signature;

  @override
  bool operator ==(Object other) => identical(this, other) || other is NewGeneration &&
    other.event == event &&
    _deepEquality.equals(other.records, records) &&
    other.revision == revision &&
    _deepEquality.equals(other.sealedKeys, sealedKeys) &&
    other.signature == signature;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (event.hashCode) +
    (records.hashCode) +
    (revision.hashCode) +
    (sealedKeys.hashCode) +
    (signature.hashCode);

  @override
  String toString() => 'NewGeneration[event=$event, records=$records, revision=$revision, sealedKeys=$sealedKeys, signature=$signature]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'event'] = this.event;
      json[r'records'] = this.records;
      json[r'revision'] = this.revision;
      json[r'sealed_keys'] = this.sealedKeys;
      json[r'signature'] = this.signature;
    return json;
  }

  /// Returns a new [NewGeneration] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static NewGeneration? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'event'), 'Required key "NewGeneration[event]" is missing from JSON.');
        assert(json[r'event'] != null, 'Required key "NewGeneration[event]" has a null value in JSON.');
        assert(json.containsKey(r'records'), 'Required key "NewGeneration[records]" is missing from JSON.');
        assert(json[r'records'] != null, 'Required key "NewGeneration[records]" has a null value in JSON.');
        assert(json.containsKey(r'revision'), 'Required key "NewGeneration[revision]" is missing from JSON.');
        assert(json[r'revision'] != null, 'Required key "NewGeneration[revision]" has a null value in JSON.');
        assert(json.containsKey(r'signature'), 'Required key "NewGeneration[signature]" is missing from JSON.');
        assert(json[r'signature'] != null, 'Required key "NewGeneration[signature]" has a null value in JSON.');
        return true;
      }());

      return NewGeneration(
        event: mapValueOfType<String>(json, r'event')!,
        records: NewSharedRecord.listFromJson(json[r'records']),
        revision: mapValueOfType<int>(json, r'revision')!,
        sealedKeys: mapCastOfType<String, String>(json, r'sealed_keys') ?? const {},
        signature: mapValueOfType<String>(json, r'signature')!,
      );
    }
    return null;
  }

  static List<NewGeneration> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <NewGeneration>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = NewGeneration.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, NewGeneration> mapFromJson(dynamic json) {
    final map = <String, NewGeneration>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = NewGeneration.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of NewGeneration-objects as value to a dart map
  static Map<String, List<NewGeneration>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<NewGeneration>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = NewGeneration.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'event',
    'records',
    'revision',
    'signature',
  };
}

