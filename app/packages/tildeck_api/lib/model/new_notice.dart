//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class NewNotice {
  /// Returns a new [NewNotice] instance.
  NewNotice({
    required this.staysAsReader,
  });

  bool staysAsReader;

  @override
  bool operator ==(Object other) => identical(this, other) || other is NewNotice &&
    other.staysAsReader == staysAsReader;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (staysAsReader.hashCode);

  @override
  String toString() => 'NewNotice[staysAsReader=$staysAsReader]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'stays_as_reader'] = this.staysAsReader;
    return json;
  }

  /// Returns a new [NewNotice] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static NewNotice? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'stays_as_reader'), 'Required key "NewNotice[stays_as_reader]" is missing from JSON.');
        assert(json[r'stays_as_reader'] != null, 'Required key "NewNotice[stays_as_reader]" has a null value in JSON.');
        return true;
      }());

      return NewNotice(
        staysAsReader: mapValueOfType<bool>(json, r'stays_as_reader')!,
      );
    }
    return null;
  }

  static List<NewNotice> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <NewNotice>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = NewNotice.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, NewNotice> mapFromJson(dynamic json) {
    final map = <String, NewNotice>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = NewNotice.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of NewNotice-objects as value to a dart map
  static Map<String, List<NewNotice>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<NewNotice>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = NewNotice.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'stays_as_reader',
  };
}

