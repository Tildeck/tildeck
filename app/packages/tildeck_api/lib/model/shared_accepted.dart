//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class SharedAccepted {
  /// Returns a new [SharedAccepted] instance.
  SharedAccepted({
    required this.id,
    required this.revision,
    required this.version,
  });

  String id;

  int revision;

  int version;

  @override
  bool operator ==(Object other) => identical(this, other) || other is SharedAccepted &&
    other.id == id &&
    other.revision == revision &&
    other.version == version;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (id.hashCode) +
    (revision.hashCode) +
    (version.hashCode);

  @override
  String toString() => 'SharedAccepted[id=$id, revision=$revision, version=$version]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'id'] = this.id;
      json[r'revision'] = this.revision;
      json[r'version'] = this.version;
    return json;
  }

  /// Returns a new [SharedAccepted] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static SharedAccepted? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'id'), 'Required key "SharedAccepted[id]" is missing from JSON.');
        assert(json[r'id'] != null, 'Required key "SharedAccepted[id]" has a null value in JSON.');
        assert(json.containsKey(r'revision'), 'Required key "SharedAccepted[revision]" is missing from JSON.');
        assert(json[r'revision'] != null, 'Required key "SharedAccepted[revision]" has a null value in JSON.');
        assert(json.containsKey(r'version'), 'Required key "SharedAccepted[version]" is missing from JSON.');
        assert(json[r'version'] != null, 'Required key "SharedAccepted[version]" has a null value in JSON.');
        return true;
      }());

      return SharedAccepted(
        id: mapValueOfType<String>(json, r'id')!,
        revision: mapValueOfType<int>(json, r'revision')!,
        version: mapValueOfType<int>(json, r'version')!,
      );
    }
    return null;
  }

  static List<SharedAccepted> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <SharedAccepted>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = SharedAccepted.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, SharedAccepted> mapFromJson(dynamic json) {
    final map = <String, SharedAccepted>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = SharedAccepted.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of SharedAccepted-objects as value to a dart map
  static Map<String, List<SharedAccepted>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<SharedAccepted>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = SharedAccepted.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'id',
    'revision',
    'version',
  };
}

