//
// AUTO-GENERATED FILE, DO NOT MODIFY!
//
// @dart=2.18

// ignore_for_file: unused_element, unused_import
// ignore_for_file: always_put_required_named_parameters_first
// ignore_for_file: constant_identifier_names
// ignore_for_file: lines_longer_than_80_chars

part of openapi.api;

class SharedPushResult {
  /// Returns a new [SharedPushResult] instance.
  SharedPushResult({
    this.accepted = const [],
    this.conflicts = const [],
    required this.revision,
  });

  List<SharedAccepted> accepted;

  List<SharedConflict> conflicts;

  int revision;

  @override
  bool operator ==(Object other) => identical(this, other) || other is SharedPushResult &&
    _deepEquality.equals(other.accepted, accepted) &&
    _deepEquality.equals(other.conflicts, conflicts) &&
    other.revision == revision;

  @override
  int get hashCode =>
    // ignore: unnecessary_parenthesis
    (accepted.hashCode) +
    (conflicts.hashCode) +
    (revision.hashCode);

  @override
  String toString() => 'SharedPushResult[accepted=$accepted, conflicts=$conflicts, revision=$revision]';

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
      json[r'accepted'] = this.accepted;
      json[r'conflicts'] = this.conflicts;
      json[r'revision'] = this.revision;
    return json;
  }

  /// Returns a new [SharedPushResult] instance and imports its values from
  /// [value] if it's a [Map], null otherwise.
  // ignore: prefer_constructors_over_static_methods
  static SharedPushResult? fromJson(dynamic value) {
    if (value is Map) {
      final json = value.cast<String, dynamic>();

      // Ensure that the map contains the required keys.
      // Note 1: the values aren't checked for validity beyond being non-null.
      // Note 2: this code is stripped in release mode!
      assert(() {
        assert(json.containsKey(r'accepted'), 'Required key "SharedPushResult[accepted]" is missing from JSON.');
        assert(json[r'accepted'] != null, 'Required key "SharedPushResult[accepted]" has a null value in JSON.');
        assert(json.containsKey(r'conflicts'), 'Required key "SharedPushResult[conflicts]" is missing from JSON.');
        assert(json[r'conflicts'] != null, 'Required key "SharedPushResult[conflicts]" has a null value in JSON.');
        assert(json.containsKey(r'revision'), 'Required key "SharedPushResult[revision]" is missing from JSON.');
        assert(json[r'revision'] != null, 'Required key "SharedPushResult[revision]" has a null value in JSON.');
        return true;
      }());

      return SharedPushResult(
        accepted: SharedAccepted.listFromJson(json[r'accepted']),
        conflicts: SharedConflict.listFromJson(json[r'conflicts']),
        revision: mapValueOfType<int>(json, r'revision')!,
      );
    }
    return null;
  }

  static List<SharedPushResult> listFromJson(dynamic json, {bool growable = false,}) {
    final result = <SharedPushResult>[];
    if (json is List && json.isNotEmpty) {
      for (final row in json) {
        final value = SharedPushResult.fromJson(row);
        if (value != null) {
          result.add(value);
        }
      }
    }
    return result.toList(growable: growable);
  }

  static Map<String, SharedPushResult> mapFromJson(dynamic json) {
    final map = <String, SharedPushResult>{};
    if (json is Map && json.isNotEmpty) {
      json = json.cast<String, dynamic>(); // ignore: parameter_assignments
      for (final entry in json.entries) {
        final value = SharedPushResult.fromJson(entry.value);
        if (value != null) {
          map[entry.key] = value;
        }
      }
    }
    return map;
  }

  // maps a json object with a list of SharedPushResult-objects as value to a dart map
  static Map<String, List<SharedPushResult>> mapListFromJson(dynamic json, {bool growable = false,}) {
    final map = <String, List<SharedPushResult>>{};
    if (json is Map && json.isNotEmpty) {
      // ignore: parameter_assignments
      json = json.cast<String, dynamic>();
      for (final entry in json.entries) {
        map[entry.key] = SharedPushResult.listFromJson(entry.value, growable: growable,);
      }
    }
    return map;
  }

  /// The list of required keys that must be present in a JSON.
  static const requiredKeys = <String>{
    'accepted',
    'conflicts',
    'revision',
  };
}

